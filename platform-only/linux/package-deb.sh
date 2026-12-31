#!/bin/bash
# Builds the fcitx5 addon, lingxi-dict and lingxi-voice and packs them into one .deb.
# Usage: LINGXI_DICTIONARY_CHANNEL_URL=https://... package-deb.sh [--with-settings] OUTPUT_DIR
# Build on the oldest supported system (Ubuntu 24.04): the package then also installs on newer ones.
# Needs: fcitx5 libfcitx5core-dev libfcitx5utils-dev libfcitx5config-dev extra-cmake-modules cmake g++
#        libpulse-dev pkg-config dpkg-dev python3 and Rust.
# --with-settings additionally requires GTK 4.14 development files and the nsh Linux backend.
set -euo pipefail
with_settings=false
if [[ ${1:-} == --with-settings ]]; then
    with_settings=true
    shift
fi
[[ $# -eq 1 && $1 != -* ]] || { sed -n '2,3p' "$0" >&2; exit 2; }
[[ "${LINGXI_DICTIONARY_CHANNEL_URL:-}" == https://* ]] || { echo "Set LINGXI_DICTIONARY_CHANNEL_URL to the HTTPS dictionary channel." >&2; exit 1; }
mkdir -p "$1"
out=$(cd "$1" && pwd)
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
version=$(python3 "$repo/distribution/app_version.py")
arch=$(dpkg --print-architecture)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root="$work/root"
cd "$repo"

# .cargo/config.toml puts all three builds under core/target.
cargo build --release --locked -p ffi
cargo build --release --locked --manifest-path platform-only/linux/dict/Cargo.toml
cargo build --release --locked --manifest-path platform-only/linux/voice/Cargo.toml
cmake -S platform-only/linux/fcitx5 -B "$work/build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr
cmake --build "$work/build" -j "$(nproc)"
ctest --test-dir "$work/build" --output-on-failure
DESTDIR="$root" cmake --install "$work/build" --strip
install -Dsm755 core/target/release/lingxi-dict "$root/usr/bin/lingxi-dict"
install -Dsm755 core/target/release/lingxi-voice "$root/usr/libexec/lingxi-voice"
install -Dm644 LICENSE "$root/usr/share/doc/lingxi-fcitx5/copyright"
# Without Fcitx5Core, CMake builds only the unit tests.
addon=$(find "$root" -name lingxi.so)
[[ -n "$addon" ]] || { echo "The fcitx5 addon was not built; install libfcitx5core-dev." >&2; exit 1; }

mkdir -p "$work/debian" "$root/DEBIAN"
printf 'Source: lingxi-fcitx5\n\nPackage: lingxi-fcitx5\nArchitecture: any\n' > "$work/debian/control"
depends=$(cd "$work" && dpkg-shlibdeps -O "$addon" "$root/usr/bin/lingxi-dict" "$root/usr/libexec/lingxi-voice")
cat > "$root/DEBIAN/control" <<CONTROL
Package: lingxi-fcitx5
Version: $version
Architecture: $arch
Maintainer: Lingxi <rootazero@users.noreply.github.com>
Installed-Size: $(du -sk --exclude=DEBIAN "$root" | cut -f1)
Depends: fcitx5, ${depends#shlibs:Depends=}
Section: utils
Priority: optional
Homepage: https://github.com/rootazero/Lingxi
Description: Lingxi Chinese input method for fcitx5
 Pinyin input with offline voice input. Dictionaries are downloaded on first use.
CONTROL
dpkg-deb --root-owner-group --build "$root" "$out/lingxi-fcitx5_${version}_${arch}.deb"

# Keep the plugin build and its shlibdeps scan independent of the GTK app.
$with_settings || exit 0
pkg-config --atleast-version=4.14 gtk4 || { echo 'lingxi-settings requires GTK >= 4.14' >&2; exit 1; }
settings=platform-only/linux/settings
cargo build --release --locked --manifest-path "$settings/Cargo.toml"
cargo test --release --locked --manifest-path "$settings/Cargo.toml"
app="$work/settings"
appdir="$app/usr/libexec/lingxi-settings"
install -Dsm755 core/target/release/lingxi-settings "$appdir/lingxi-settings"
install -Dm644 "$settings/nsh/app.json" "$appdir/nsh/app.json"
mkdir -p "$app/usr/bin" "$app/DEBIAN"
ln -s ../libexec/lingxi-settings/lingxi-settings "$app/usr/bin/lingxi-settings"
install -Dm644 "$settings/lingxi-settings.desktop" "$app/usr/share/applications/lingxi-settings.desktop"
install -Dm644 LICENSE "$app/usr/share/doc/lingxi-settings/copyright"
printf '\nPackage: lingxi-settings\nArchitecture: any\n' >> "$work/debian/control"
settings_deps=$(cd "$work" && dpkg-shlibdeps -O "$appdir/lingxi-settings")
cat > "$app/DEBIAN/control" <<CONTROL
Package: lingxi-settings
Version: $version
Architecture: $arch
Maintainer: Lingxi <rootazero@users.noreply.github.com>
Installed-Size: $(du -sk --exclude=DEBIAN "$app" | cut -f1)
Depends: lingxi-fcitx5 (= $version), libgtk-4-1 (>= 4.14), ${settings_deps#shlibs:Depends=}
Section: utils
Priority: optional
Homepage: https://github.com/rootazero/Lingxi
Description: GTK settings for the Lingxi fcitx5 input method
 Configure voice shortcuts and auxiliary codes via the fcitx5 session bus.
CONTROL
settings_deb="$out/lingxi-settings_${version}_${arch}.deb"
dpkg-deb --root-owner-group --build "$app" "$settings_deb"
bash "$settings/test-packages.sh" "$out/lingxi-fcitx5_${version}_${arch}.deb" "$settings_deb"
