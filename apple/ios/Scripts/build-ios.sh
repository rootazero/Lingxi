#!/usr/bin/env bash
# Deterministic iOS build wrapper: shared Rust/dictionaries, platform-only Xcode packaging.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
IOS_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
REPO_ROOT=$(cd "$IOS_ROOT/../.." && pwd)
PROJECT="$IOS_ROOT/LingxiIOS.xcodeproj"
SCHEME="LingxiIOS"
DEFAULT_SIMULATOR="C43F405F-6C9F-4CFA-BEC9-5E479DC987CD"

fail() { printf 'build-ios.sh: error: %s\n' "$1" >&2; exit 1; }
usage() {
    cat <<'USAGE'
Usage:
  build-ios.sh --simulator [--destination UDID] [--full-dictionaries DIR]
  build-ios.sh --simulator-signed [--destination UDID] [--full-dictionaries DIR]
  build-ios.sh --device-unsigned
  build-ios.sh --archive --signing-identity ID --team-id TEAM [options] -- [extra xcodebuild settings]

All lanes stage the shared complete base.lx/domain.lx dictionary and normally build
Rust iOS archives. With --current-receipt RECEIPT, validate and consume the existing
fixed-path archives owned by build-rust-ios.sh --current-receipt RECEIPT instead;
no Cargo rebuild. The receipt is rechecked after Xcode/bundle auditing.

The simulator lane is intentionally unsigned for offline CI. Use
--simulator-signed for interactive keyboard-host testing so Xcode embeds the
local simulated entitlements. The device-unsigned lane builds the real device App and
packs .build/Lingxi-unsigned.ipa; no device installs it until it is signed. Archive lane refuses to run without an explicit
signing identity and team; provisioning/profile settings may be passed after
`--` (for example PROVISIONING_PROFILE_SPECIFIER=...). With --current-receipt,
only PROVISIONING_PROFILE_SPECIFIER and PROVISIONING_PROFILE assignments are accepted;
link/compiler/xcconfig and duplicate overrides are rejected before building.
USAGE
}

LANE=""
SIGNED_SIMULATOR=0
DESTINATION="$DEFAULT_SIMULATOR"
DICTIONARY_CHANNEL="${LINGXI_DICTIONARY_CHANNEL_URL:-}"
SIGNING_IDENTITY=""
TEAM_ID=""
ARCHIVE_PATH="$IOS_ROOT/.build/archive/Lingxi.xcarchive"
EXTRA_XCODEBUILD=()
CURRENT_RECEIPT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --simulator) LANE=simulator; shift ;;
        --simulator-signed) LANE=simulator; SIGNED_SIMULATOR=1; shift ;;
        --device-unsigned) LANE=device-unsigned; shift ;;
        --archive) LANE=archive; shift ;;
        --current-receipt) [[ $# -ge 2 && -n $2 ]] || fail "--current-receipt requires a path"; CURRENT_RECEIPT=$2; shift 2 ;;
        --destination) [[ $# -ge 2 ]] || fail "--destination requires a simulator UDID"; DESTINATION=$2; shift 2 ;;
        --full-dictionaries) fail "dictionary bundling is obsolete; use independent distribution" ;;
        --signing-identity) [[ $# -ge 2 ]] || fail "--signing-identity requires an identity"; SIGNING_IDENTITY=$2; shift 2 ;;
        --team-id) [[ $# -ge 2 ]] || fail "--team-id requires a team"; TEAM_ID=$2; shift 2 ;;
        --archive-path) [[ $# -ge 2 ]] || fail "--archive-path requires a path"; ARCHIVE_PATH=$2; shift 2 ;;
        --)
            shift
            EXTRA_XCODEBUILD=("$@")
            break
            ;;
        -h|--help) usage; exit 0 ;;
        *) fail "unknown argument: $1 (use --help)" ;;
    esac
done

[[ -n "$LANE" ]] || { usage >&2; exit 2; }
if [[ "$LANE" != simulator ]]; then
    python3 - "$DICTIONARY_CHANNEL" <<'PYCHANNEL' || fail "set a valid HTTPS LINGXI_DICTIONARY_CHANNEL_URL before packaging"
import sys
from urllib.parse import urlsplit
u = urlsplit(sys.argv[1])
assert u.scheme == "https" and u.hostname and not u.username and not u.password and not u.fragment
PYCHANNEL
elif [[ -n "$DICTIONARY_CHANNEL" ]]; then
    python3 - "$DICTIONARY_CHANNEL" <<'PYCHANNEL' || fail "LINGXI_DICTIONARY_CHANNEL_URL must be a valid URL"
import sys
from urllib.parse import urlsplit
u = urlsplit(sys.argv[1])
assert u.scheme in ("https", "http") and u.hostname and not u.username and not u.password and not u.fragment
if u.scheme == "http" and u.hostname not in ("127.0.0.1", "localhost", "::1"):
    raise ValueError("HTTP channel URLs are only allowed for localhost development")
PYCHANNEL
fi
if [[ "$LANE" == archive && ( -z "$SIGNING_IDENTITY" || -z "$TEAM_ID" ) ]]; then
    fail "archive lane requires --signing-identity and --team-id; unsigned archive is not supported"
fi

# Current receipts bind the native link input; only provisioning may vary.
if [[ -n "$CURRENT_RECEIPT" ]]; then
    SEEN_SIGNING_KEYS=" "
    for setting in "${EXTRA_XCODEBUILD[@]}"; do
        key=${setting%%=*}
        [[ "$setting" == *=?* && "$setting" != *$'\n'* && "$setting" != *$'\r'* ]] \
            || fail "current-receipt archive accepts only signing profile assignments"
        case "$key" in
            PROVISIONING_PROFILE_SPECIFIER|PROVISIONING_PROFILE) ;;
            *) fail "current-receipt archive rejects non-signing override: $key" ;;
        esac
        [[ "$SEEN_SIGNING_KEYS" != *" $key "* ]] || fail "duplicate signing profile assignment: $key"
        SEEN_SIGNING_KEYS+="$key "
    done
fi

check_current_receipt() {
    python3 -I "$SCRIPT_DIR/check-ios-inputs.py" prerequisites --current-receipt "$CURRENT_RECEIPT"
}
if [[ -n "$CURRENT_RECEIPT" ]]; then
    check_current_receipt
fi
"$SCRIPT_DIR/prepare-ios-resources.sh"
if [[ -z "$CURRENT_RECEIPT" ]]; then "$SCRIPT_DIR/build-rust-ios.sh"; fi

if [[ "$LANE" == simulator ]]; then
    DERIVED="$IOS_ROOT/.build/ios-simulator-derived"
    XCODE_SETTINGS=(ARCHS=arm64 ONLY_ACTIVE_ARCH=YES "LINGXI_DICTIONARY_CHANNEL_URL=$DICTIONARY_CHANNEL")
    if [[ "$SIGNED_SIMULATOR" -eq 0 ]]; then
        XCODE_SETTINGS+=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
    fi
    xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
        -destination "platform=iOS Simulator,id=$DESTINATION" \
        -derivedDataPath "$DERIVED" -disableAutomaticPackageResolution \
        -onlyUsePackageVersionsFromResolvedFile build "${XCODE_SETTINGS[@]}"
    python3 -I "$SCRIPT_DIR/check-ios-inputs.py" bundle \
        "$DERIVED/Build/Products/Release-iphonesimulator/Lingxi.app"
    if [[ -n "$CURRENT_RECEIPT" ]]; then check_current_receipt; fi
    if [[ "$SIGNED_SIMULATOR" -eq 1 ]]; then
        printf 'iOS signed simulator build PASS: %s\n' "$DESTINATION"
    else
        printf 'iOS unsigned simulator build PASS: %s\n' "$DESTINATION"
    fi
    exit 0
fi

if [[ "$LANE" == device-unsigned ]]; then
    DERIVED="$IOS_ROOT/.build/ios-device-derived"
    xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
        -destination 'generic/platform=iOS' -derivedDataPath "$DERIVED" \
        -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile build \
        ARCHS=arm64 "LINGXI_DICTIONARY_CHANNEL_URL=$DICTIONARY_CHANNEL" \
        CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
    APP="$DERIVED/Build/Products/Release-iphoneos/Lingxi.app"
    python3 -I "$SCRIPT_DIR/check-ios-inputs.py" bundle "$APP"
    if [[ -n "$CURRENT_RECEIPT" ]]; then check_current_receipt; fi
    IPA="$IOS_ROOT/.build/Lingxi-unsigned.ipa"
    rm -rf "$DERIVED/Payload" "$IPA"
    mkdir "$DERIVED/Payload"
    ditto "$APP" "$DERIVED/Payload/Lingxi.app"
    ditto -c -k --keepParent "$DERIVED/Payload" "$IPA"
    printf 'iOS unsigned device build PASS: %s\n' "$IPA"
    exit 0
fi

if [[ -n "$CURRENT_RECEIPT" ]]; then
    EXTRA_XCODEBUILD+=("LINGXI_IOS_FFI_ARCHIVE=$REPO_ROOT/core/target/aarch64-apple-ios/release/libffi.a")
fi
mkdir -p "$(dirname "$ARCHIVE_PATH")"
xcodebuild archive -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$ARCHIVE_PATH" \
    -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$SIGNING_IDENTITY" \
    DEVELOPMENT_TEAM="$TEAM_ID" "LINGXI_DICTIONARY_CHANNEL_URL=$DICTIONARY_CHANNEL" "${EXTRA_XCODEBUILD[@]}"
python3 -I "$SCRIPT_DIR/check-ios-inputs.py" signed \
    "$ARCHIVE_PATH/Products/Applications/Lingxi.app"
if [[ -n "$CURRENT_RECEIPT" ]]; then check_current_receipt; fi
printf 'iOS signed archive build PASS: %s\n' "$ARCHIVE_PATH"
