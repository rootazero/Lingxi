#!/usr/bin/env bash
# End-to-end check of the fcitx5 addon in a private X server and D-Bus session: types into a
# GTK3 entry through the real fcitx5 GTK module and compares what the entry received.
#
#   run.sh BUILD_DIR BASE_LX [VOICE_WAV VOICE_EXPECT]
#
# Set LINGXI_E2E_LOG=FILE to keep the fcitx5 debug log. Without VOICE_WAV the voice protocol
# cases run against test/e2e/fake_voice.py. Real voice cases also need LINGXI_VOICE_HELPER, LINGXI_VOICE_MODEL and LINGXI_E2E_SINK (a
# PulseAudio sink whose monitor is the default source, i.e. a virtual microphone).
set -euo pipefail

if [[ -z "${LINGXI_E2E_INNER:-}" ]]; then
    export LINGXI_E2E_INNER=1
    exec dbus-run-session -- "$0" "$@"
fi

here=$(cd "$(dirname "$0")" && pwd)
build=$(realpath "$1")
base=$(realpath "$2")
wav=${3:-}
expect_voice=${4:-}
work=$(mktemp -d)
pids=()
cleanup() {
    for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
    wait 2>/dev/null || true
    if [[ -n "${LINGXI_E2E_LOG:-}" && -f "$work/fcitx5.log" ]]; then cp "$work/fcitx5.log" "$LINGXI_E2E_LOG"; fi
    rm -rf "$work"
}
trap cleanup EXIT

export XDG_CONFIG_HOME=$work/config XDG_DATA_HOME=$work/data XDG_CACHE_HOME=$work/cache
mkdir -p "$XDG_CONFIG_HOME/lingxi/dict/base" "$XDG_CONFIG_HOME/fcitx5" \
    "$XDG_DATA_HOME/fcitx5/addon" "$XDG_DATA_HOME/fcitx5/inputmethod" "$work/addons"
ln -s "$base" "$XDG_CONFIG_HOME/lingxi/dict/base/base.lx"
cp "$build/lingxi.so" "$work/addons/"
cp "$build/lingxi-addon.conf" "$XDG_DATA_HOME/fcitx5/addon/lingxi.conf"
cp "$here/../../data/lingxi.conf" "$XDG_DATA_HOME/fcitx5/inputmethod/lingxi.conf"
cat >"$XDG_CONFIG_HOME/fcitx5/profile" <<'EOF'
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=lingxi

[Groups/0/Items/0]
Name=keyboard-us
Layout=

[Groups/0/Items/1]
Name=lingxi
Layout=

[GroupOrder]
0=Default
EOF
# fcitx5 already switches the input method off in password fields; allow it there so the
# password case checks Lingxi's own refusal.
printf '[Behavior]\nAllowInputMethodForPassword=True\n' >"$XDG_CONFIG_HOME/fcitx5/config"
if [[ -z "$wav" ]]; then
    export LINGXI_VOICE_HELPER=$here/fake_voice.py
fi
export FCITX_ADDON_DIRS="$work/addons:$(pkg-config --variable=libdir Fcitx5Core)/fcitx5"

display=:$((70 + RANDOM % 100))
Xvfb "$display" -screen 0 1024x768x24 -nolisten tcp >"$work/xvfb.log" 2>&1 &
pids+=($!)
export DISPLAY=$display GTK_IM_MODULE=fcitx QT_IM_MODULE=fcitx XMODIFIERS=@im=fcitx
for _ in $(seq 50); do xdpyinfo >/dev/null 2>&1 && break; sleep 0.1; done

log=$work/fcitx5.log
fcitx5 --verbose='default=5' >"$log" 2>&1 &
pids+=($!)
# Poll with NameHasOwner: calling fcitx5 itself before it owns its name would make D-Bus
# activate a second fcitx5 (without this environment) that steals the name.
fcitx_ready() {
    dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus \
        org.freedesktop.DBus.NameHasOwner string:org.fcitx.Fcitx5 2>/dev/null | grep -q true
}
for _ in $(seq 100); do fcitx_ready && break; sleep 0.1; done
fcitx_ready || { echo "fcitx5 did not start"; cat "$log"; exit 1; }

coproc APP { exec python3 -u "$here/entry.py" 2>"$work/app.err"; }
pids+=("$APP_PID")
for _ in $(seq 100); do grep -q ready "$work/app.err" 2>/dev/null && break; sleep 0.1; done
xdotool search --sync --name lingxi-e2e windowfocus --sync >/dev/null
sleep 0.5
fcitx5-remote -s lingxi
[[ "$(fcitx5-remote -n)" == lingxi ]] || { echo "lingxi did not become active"; cat "$log"; exit 1; }

failures=0
read_entry() {
    kill -USR1 "$APP_PID"
    local line
    IFS= read -r -t 5 line <&"${APP[0]}"
    python3 -c 'import json,sys; print(json.loads(sys.argv[1])["text"])' "$line"
}
check() { # name expected actual
    if [[ "$3" == "$2" ]]; then
        printf 'PASS %-22s %s\n' "$1" "$3"
    else
        printf 'FAIL %-22s expected [%s] got [%s]\n' "$1" "$2" "$3"
        failures=$((failures + 1))
    fi
}
keys() { xdotool type --delay 40 "$1"; }
press() { xdotool key --delay 40 "$@"; sleep 0.2; }
wait_log() { # pattern timeout_s
    for _ in $(seq $(($2 * 10))); do grep -q "$1" "$log" && return 0; sleep 0.1; done
    return 1
}

keys nihao; press space;                    check space-confirms "你好" "$(read_entry)"
keys shurufa; press Return;                 check enter-commits-raw "shurufa" "$(read_entry)"
keys wo; press comma;                       check punct-confirms-first "我," "$(read_entry)"
keys nihaoa; press BackSpace; press space;  check backspace-edits "你好" "$(read_entry)"
keys nihao; press Escape;                   check escape-cancels "" "$(read_entry)"
press shift+a; keys 1;                      check english-outside "A1" "$(read_entry)"
keys ceshi; press 1;                        check digit-selects "测试" "$(read_entry)"

# Voice: hold Control+Alt+V, play the recording into the virtual microphone, release.
since() { tail -n "+$(($1 + 1))" "$log"; }
wait_new() { # pattern timeout_s from_line
    for _ in $(seq $(($2 * 10))); do since "$3" | grep -q "$1" && return 0; sleep 0.1; done
    return 1
}
talk() { # name; extra xdotool args run right after the first press
    local name=$1 mark voice
    shift
    mark=$(wc -l <"$log")
    xdotool keydown ctrl+alt+v "$@"
    if wait_new 'voice event listening' 20 "$mark"; then
        paplay --device="$LINGXI_E2E_SINK" "$wav"
        sleep 1
    fi
    xdotool keyup v keyup alt keyup ctrl
    wait_new 'voice event final\|voice event failed' 15 "$mark" || true
    sleep 0.3
    voice=$(read_entry)
    if [[ "$voice" == *"$expect_voice"* ]]; then
        printf 'PASS %-22s %s\n' "$name" "$voice"
    else
        printf 'FAIL %-22s expected *%s* got [%s]\n' "$name" "$expect_voice" "$voice"
        since "$mark" | grep 'voice event' || true
        failures=$((failures + 1))
    fi
}
if [[ -z "$wav" ]]; then
    # Release while session 1 is still starting, then press again. The fake helper answers the
    # cancel only when the next start arrives, so session 1's `cancelled` reaches the host after
    # session 2 began and must not end it.
    mark=$(wc -l <"$log")
    xdotool keydown ctrl+alt+v
    sleep 0.05
    xdotool keyup v keydown v
    wait_new 'voice event listening' 5 "$mark" || true
    xdotool keyup v keyup alt keyup ctrl
    wait_new 'voice event final' 5 "$mark" || true
    sleep 0.3
    check stale-cancel "第2段" "$(read_entry)"

    # Escape while listening drops the session; releasing afterwards commits nothing.
    mark=$(wc -l <"$log")
    xdotool keydown ctrl+alt+v
    wait_new 'voice event listening' 5 "$mark" || true
    press Escape
    xdotool keyup v keyup alt keyup ctrl
    sleep 0.3
    check escape-cancels-voice "" "$(read_entry)"

    # Password fields never reach the voice helper.
    kill -USR2 "$APP_PID"
    IFS= read -r -t 5 _ <&"${APP[0]}"
    sleep 0.3
    mark=$(wc -l <"$log")
    xdotool keydown ctrl+alt+v
    sleep 0.8
    xdotool keyup v keyup alt keyup ctrl
    sleep 0.3
    if since "$mark" | grep -q 'voice event'; then
        printf 'FAIL %-22s helper received a session\n' password-no-voice
        failures=$((failures + 1))
    else
        check password-no-voice "" "$(read_entry)"
    fi
    kill -USR2 "$APP_PID"
    IFS= read -r -t 5 _ <&"${APP[0]}"
else
    : "${LINGXI_VOICE_HELPER:?}" "${LINGXI_VOICE_MODEL:?}" "${LINGXI_E2E_SINK:?}"
    talk hold-to-talk
    # Release and press again at once: events of the abandoned session must not end the new one.
    talk rapid-repress keyup v keydown v
fi

# Key-path timing of the host (core call + UI update), from the debug log.
percentiles() { # label; reads one integer per line
    sort -n | awk -v label="$1" '{v[NR]=$1} END {if (NR) printf "%s n=%d P50=%dus P95=%dus P99=%dus max=%dus\n",
        label, NR, v[int(NR*0.5+0.5)], v[int(NR*0.95+0.5)], v[int(NR*0.99+0.5)], v[NR]}'
}
sed -n 's/.*lingxi: key [0-9]* took \([0-9]*\)us core \([0-9]*\)us.*/\1/p' "$log" | percentiles "key path (core+UI)"
sed -n 's/.*lingxi: key [0-9]* took \([0-9]*\)us core \([0-9]*\)us.*/\2/p' "$log" | percentiles "core call         "
grep -E 'E[0-9]{4}|lingxi: .*(failed|cannot)' "$log" | head -5 || true
exit $((failures > 0))
