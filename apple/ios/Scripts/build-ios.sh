#!/usr/bin/env bash
# Deterministic iOS build wrapper: shared Rust/dictionaries, platform-only Xcode packaging.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
IOS_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
REPO_ROOT=$(cd "$IOS_ROOT/../.." && pwd)
PROJECT="$IOS_ROOT/LingxiIOS.xcodeproj"
SCHEME="LingxiIOS"
DEFAULT_DICTIONARIES="$REPO_ROOT/core/data/out"
DEFAULT_SIMULATOR="C43F405F-6C9F-4CFA-BEC9-5E479DC987CD"

fail() { printf 'build-ios.sh: error: %s\n' "$1" >&2; exit 1; }
usage() {
    cat <<'USAGE'
Usage:
  build-ios.sh --simulator [--destination UDID] [--full-dictionaries DIR]
  build-ios.sh --simulator-signed [--destination UDID] [--full-dictionaries DIR]
  build-ios.sh --archive --signing-identity ID --team-id TEAM [options] -- [extra xcodebuild settings]

All lanes stage the shared complete base.lx/domain.lx dictionary and build the
Rust iOS archives before invoking the platform-only Xcode target.

The simulator lane is intentionally unsigned for offline CI. Use
--simulator-signed for interactive keyboard-host testing so Xcode embeds the
local simulated entitlements. Archive lane refuses to run without an explicit
signing identity and team; provisioning/profile settings may be passed after
`--` (for example PROVISIONING_PROFILE_SPECIFIER=...).
USAGE
}

LANE=""
SIGNED_SIMULATOR=0
DESTINATION="$DEFAULT_SIMULATOR"
DICTIONARIES="$DEFAULT_DICTIONARIES"
SIGNING_IDENTITY=""
TEAM_ID=""
ARCHIVE_PATH="$IOS_ROOT/.build/archive/Lingxi.xcarchive"
EXTRA_XCODEBUILD=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --simulator) LANE=simulator; shift ;;
        --simulator-signed) LANE=simulator; SIGNED_SIMULATOR=1; shift ;;
        --archive) LANE=archive; shift ;;
        --destination) [[ $# -ge 2 ]] || fail "--destination requires a simulator UDID"; DESTINATION=$2; shift 2 ;;
        --full-dictionaries) [[ $# -ge 2 ]] || fail "--full-dictionaries requires a directory"; DICTIONARIES=$2; shift 2 ;;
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
[[ "$DICTIONARIES" == /* ]] || fail "dictionary directory must be absolute: $DICTIONARIES"
[[ -d "$DICTIONARIES" ]] || fail "dictionary directory is unavailable: $DICTIONARIES"
if [[ "$LANE" == archive && ( -z "$SIGNING_IDENTITY" || -z "$TEAM_ID" ) ]]; then
    fail "archive lane requires --signing-identity and --team-id; unsigned archive is not supported"
fi

"$SCRIPT_DIR/prepare-ios-resources.sh" --full-dictionaries "$DICTIONARIES"
"$SCRIPT_DIR/build-rust-ios.sh"

if [[ "$LANE" == simulator ]]; then
    DERIVED="$IOS_ROOT/.build/ios-simulator-derived"
    XCODE_SETTINGS=(ARCHS=arm64 ONLY_ACTIVE_ARCH=YES)
    if [[ "$SIGNED_SIMULATOR" -eq 0 ]]; then
        XCODE_SETTINGS+=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
    fi
    xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
        -destination "platform=iOS Simulator,id=$DESTINATION" \
        -derivedDataPath "$DERIVED" -disableAutomaticPackageResolution \
        -onlyUsePackageVersionsFromResolvedFile build "${XCODE_SETTINGS[@]}"
    python3 -I "$SCRIPT_DIR/check-ios-inputs.py" bundle \
        "$DERIVED/Build/Products/Release-iphonesimulator/Lingxi.app"
    if [[ "$SIGNED_SIMULATOR" -eq 1 ]]; then
        printf 'iOS signed simulator build PASS: %s\n' "$DESTINATION"
    else
        printf 'iOS unsigned simulator build PASS: %s\n' "$DESTINATION"
    fi
    exit 0
fi

mkdir -p "$(dirname "$ARCHIVE_PATH")"
xcodebuild archive -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$ARCHIVE_PATH" \
    -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$SIGNING_IDENTITY" \
    DEVELOPMENT_TEAM="$TEAM_ID" "${EXTRA_XCODEBUILD[@]}"
python3 -I "$SCRIPT_DIR/check-ios-inputs.py" signed \
    "$ARCHIVE_PATH/Products/Applications/Lingxi.app"
printf 'iOS signed archive build PASS: %s\n' "$ARCHIVE_PATH"
