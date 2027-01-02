#!/usr/bin/env bash
# End-to-end check of the fcitx5 addon in a private X server and D-Bus session: types into a
# GTK3 entry through the real fcitx5 GTK module and compares what the entry received.
#
#   run.sh BUILD_DIR BASE_LX [VOICE_WAV VOICE_EXPECT]
#
# Set LINGXI_E2E_SETTINGS to the optional settings binary to check process isolation.
# Set LINGXI_E2E_LOG=FILE to keep the fcitx5 debug log. Without VOICE_WAV the voice protocol
# cases run against test/e2e/fake_voice.py. Real voice cases also need LINGXI_VOICE_HELPER, LINGXI_VOICE_MODEL and LINGXI_E2E_SINK (a
# PulseAudio sink whose monitor is the default source, i.e. a virtual microphone).
# Set LINGXI_E2E_STROKES=FILE to a built aux-strokes.tsv, with aux-strokes-metadata.json beside
# it, to also type with the real stroke table.
# Set LINGXI_E2E_DICT=FILE to a lingxi-dict built with the test-channel feature to also check the
# first download and official tables. BASE_LX must then lie in a complete core/data/out.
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
fcitx_pid=$!
pids+=("$fcitx_pid")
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

# Use the client text as the oracle for both page navigation and a repeated selection.
keys hao; press Page_Down; press 1
page_two=$(read_entry)
check next-page-distinct yes "$([[ -n "$page_two" && "$page_two" != 好 ]] && echo yes || echo no)"
keys hao; press Page_Down; press Page_Up; press 1
check previous-page-first 好 "$(read_entry)"
keys haoa; press BackSpace; press Page_Down; press 1
check retype-page-two "$page_two" "$(read_entry)"
keys ni; press space; check before-phrase 你 "$(read_entry)"
keys daoshiwotongzhini; press space
check stable-phrase-after-commit 到时我通知你 "$(read_entry)"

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

# Auxiliary codes. The tables are written here with made-up codes; only the optional stroke cases
# at the end use a published table.
read_preedit() {
    kill -HUP "$APP_PID"
    local line
    IFS= read -r -t 5 line <&"${APP[0]}"
    python3 -c 'import json,sys; print(json.loads(sys.argv[1])["preedit"])' "$line"
}
check_preedit() { sleep 0.3; check "$1" "$2" "$(read_preedit)"; } # name expected
check_entry() { sleep 0.3; check "$1" "$2" "$(read_entry)"; }    # name expected
check_contains() { # name needle file_or_text
    if grep -qF -- "$2" <<<"$3"; then
        printf 'PASS %-22s %s\n' "$1" "$2"
    else
        printf 'FAIL %-22s missing [%s]\n' "$1" "$2"
        failures=$((failures + 1))
    fi
}
top() { keys "$1"; press space; read_entry; } # what Space commits for this pinyin now
cancel() { press Escape; press Escape; }
panel() { xdotool search --onlyvisible --name 'Fcitx5 Input Window' 2>/dev/null | head -1 || true; }
click_panel() { # clicks the middle of the candidate window
    local id WINDOW X Y WIDTH HEIGHT SCREEN
    id=$(panel)
    [[ -n "$id" ]] || return 0
    eval "$(xdotool getwindowgeometry --shell "$id")"
    xdotool mousemove $((X + WIDTH / 2)) $((Y + HEIGHT / 2)) click 1
    sleep 0.3
}
# Switching to Lingxi must leave the reason on screen. fcitx5 shows the input method name at the
# same moment and hides a panel holding nothing else after one second.
check_notice() { # name
    fcitx5-remote -s keyboard-us
    sleep 0.3
    fcitx5-remote -s lingxi
    sleep 1.6
    if [[ -n "${LINGXI_E2E_SHOTS:-}" ]]; then import -window root "$LINGXI_E2E_SHOTS/$1.png" || true; fi
    check "$1" shown "$([[ -n "$(panel)" ]] && echo shown || echo hidden)"
}

check_panel() { # name shown|hidden
    sleep 0.3
    if [[ -n "${LINGXI_E2E_SHOTS:-}" ]]; then import -window root "$LINGXI_E2E_SHOTS/$1.png" || true; fi
    check "$1" "$2" "$([[ -n "$(panel)" ]] && echo shown || echo hidden)"
}

restart_fcitx() {
    kill "$fcitx_pid"
    wait "$fcitx_pid" 2>/dev/null || true
    for _ in $(seq 100); do fcitx_ready || break; sleep 0.1; done
    fcitx5 --verbose='default=5' >>"$log" 2>&1 &
    fcitx_pid=$!
    pids+=("$fcitx_pid")
    for _ in $(seq 100); do fcitx_ready && break; sleep 0.1; done
    for _ in $(seq 50); do
        sleep 0.2
        fcitx5-remote -s lingxi 2>/dev/null || true
        [[ "$(fcitx5-remote -n 2>/dev/null)" == lingxi ]] && break
    done
    sleep 0.5
}

tables=$XDG_CONFIG_HOME/lingxi/dict/auxiliary/imported/tables
write_table() { # id display_name declared_usable records
    mkdir -p "$tables/$1"
    printf '{"schema_version":1,"id":"%s","display_name":"%s","format":"lingxi-aux-tsv-v1","word_rule":"none","table_sha256":"unchecked","source_kind":"user_import","source_name":"e2e","redistribution":"user_supplied","license_evidence":"written for this test","record_counts":{"read":%s,"usable":%s,"skipped":0}}' \
        "$1" "$2" "$3" "$3" >"$tables/$1/manifest.json"
    printf '%b' "$4" >"$tables/$1/table.tsv"
}
write_table e2e-own 'E2E 自测表' 2 '号\tqx\n浩\tzz\n'
write_table e2e-miscount 'E2E 记录数不符' 5 '号\tqx\n'
write_table e2e-swapped 'E2E 对调表' 2 '号\tzz\n浩\tqx\n'
write_table e2e-unreadable 'E2E 不可读' 2 '号\tqx\n浩\tzz\n'
chmod 000 "$tables/e2e-unreadable/table.tsv"

conf=$XDG_CONFIG_HOME/fcitx5/conf/lingxi.conf
controller() { # method args...
    dbus-send --session --print-reply --dest=org.fcitx.Fcitx5 /controller \
        "org.fcitx.Fcitx.Controller1.$1" "${@:2}"
}
write_conf() { # enabled trigger table
    mkdir -p "$(dirname "$conf")"
    printf 'AuxiliaryEnabled=%s\nAuxiliaryTrigger=%s\nAuxiliaryTable=%s\n' "$@" >"$conf"
}
reload_conf() { write_conf "$@"; controller ReloadAddonConfig string:lingxi >/dev/null; sleep 0.3; }
set_config() { # key value ...; the call the configuration tool makes
    python3 -I - "$@" <<'PY'
import sys

from gi.repository import Gio, GLib

values = {k: GLib.Variant("s", v) for k, v in zip(sys.argv[1::2], sys.argv[2::2])}
Gio.bus_get_sync(Gio.BusType.SESSION, None).call_sync(
    "org.fcitx.Fcitx5", "/controller", "org.fcitx.Fcitx.Controller1", "SetConfig",
    GLib.Variant("(sv)", ("fcitx://config/addon/lingxi", GLib.Variant("a{sv}", values))),
    None, Gio.DBusCallFlags.NONE, 5000, None)
PY
    sleep 0.3
}

plain=$(top hao)
[[ "$plain" != 号 && "$plain" != 浩 && -n "$plain" ]] ||
    { echo "FAIL aux-precondition       hao already commits [$plain]"; failures=$((failures + 1)); }
keys 'hao;';                                check_entry aux-off-punct "$plain;"

set_config AuxiliaryEnabled True AuxiliaryTable e2e-own
keys 'hao;qx';                              check_preedit aux-preedit "hao;qx"
press space;                                check_entry aux-selects "号"
keys 'hao;zz'; press 1;                     check_entry aux-digit-selects "浩"
keys 'hao;q'; press Return;                 check_entry aux-enter-raw "hao"
keys 'hao;;';                               check_preedit aux-repeat-trigger "hao;"
check_entry aux-repeat-no-commit ""
cancel

keys 'hao;q'; press Escape;                 check_preedit aux-escape "hao"
press Escape;                               check_preedit aux-escape-twice ""
check_entry aux-escape-no-commit ""

keys 'hao;q'; press BackSpace;              check_preedit aux-backspace-code "hao;"
press BackSpace;                            check_preedit aux-backspace-exit "hao"
keys ';';                                   check_preedit aux-reenter "hao;"
cancel

keys 'hao;w'; press space;                  check_entry aux-empty-space ""
check_preedit aux-empty-kept "hao;w"
keys '1';                                   check_entry aux-empty-swallows ""
check_preedit aux-empty-still "hao;w"
cancel

# With no candidate left the panel would disappear; it stays to say that nothing matches.
keys 'hao;w';                               check_panel aux-empty-notice shown
press BackSpace;                            check_panel aux-empty-code-panel shown
cancel;                                     check_panel aux-notice-cleared hidden

keys 'hao;qx'; click_panel;                 check_entry aux-click-selects "号"
check_preedit aux-click-done ""
cancel

# Any other key leaves the segment first and then acts as it does on plain pinyin.
plain=$(top hao)
keys 'hao;qx,';                             check_entry aux-punct-leaves "$plain,"
plain=$(top hao)
keys 'hao;w,';                              check_entry aux-empty-punct "$plain,"
for suffix in A "'"; do
    keys "hao$suffix"; sleep 0.3; without=$(read_preedit); cancel; read_entry >/dev/null
    keys "hao;q$suffix";                    check_preedit "aux-leaves-on-$suffix" "$without"
    cancel;                                 check_entry "aux-no-commit-on-$suffix" ""
done

# A shortcut closes the segment, keeps the pinyin and reaches the application; a modifier pressed
# on its own changes nothing.
keys 'hao;q'; press ctrl;                   check_preedit aux-modifier-keeps "hao;q"
press ctrl+b;                               check_preedit aux-shortcut-leaves "hao"
cancel;                                     check_entry aux-shortcut-no-commit ""

incomplete=$(top nih)
keys 'nih;';                                check_entry aux-incomplete "$incomplete;"

set_config AuxiliaryTrigger -
keys 'hao-zz'; press space;                 check_entry aux-dash-trigger "浩"
plain=$(top hao)
keys 'hao;';                                check_entry aux-dash-semicolon "$plain;"
for trigger in '=' ':' '?'; do
    set_config AuxiliaryTrigger "$trigger"
    keys "hao${trigger}zz"; press space;    check_entry "aux-trigger-$trigger" "浩"
done
set_config AuxiliaryTrigger ';'

# Changing the settings in the middle of a composition keeps the pinyin and commits nothing.
keys 'hao;q'
set_config AuxiliaryTable e2e-swapped
check_preedit aux-live-swap "hao"
check_entry aux-live-swap-no-commit ""
keys ';zz'; press space;                    check_entry aux-live-swap-applies "号"
set_config AuxiliaryTable e2e-own
plain=$(top hao)
keys 'hao;q'
set_config AuxiliaryEnabled False
check_preedit aux-live-off "hao"
check_entry aux-live-no-commit ""
press space;                                check_entry aux-live-then-space "$plain"
keys 'hao;';                                check_entry aux-disabled-punct "$plain;"

set_config AuxiliaryEnabled True AuxiliaryTrigger a
plain=$(top hao)
keys 'hao;';                                check_entry aux-bad-trigger "$plain;"
check_contains aux-bad-trigger-why '触发键须是' "$(cat "$log")"
check_contains aux-bad-trigger-kept 'AuxiliaryTrigger=a' "$(cat "$conf")"

# Reject malformed boolean updates as a unit, but preserve the legacy invalid-trigger rule.
reload_conf True ';' e2e-own
set_config AuxiliaryEnabled broken AuxiliaryTrigger ','
check_contains invalid-bool-kept 'AuxiliaryTrigger=;' "$(cat "$conf")"
keys 'hao;zz'; press space;                 check_entry invalid-bool-old-trigger "浩"

# The file may have been changed externally since the last reload. A failed
# save must not load the external change or publish the failed candidate.
write_conf True ':' e2e-own
mark=$(wc -l <"$log")
if [[ $(id -u) -ne 0 ]]; then
    chmod 500 "$(dirname "$conf")"
else
    # A directory at the target path also prevents atomic rename as root.
    mv "$conf" "$conf.saved"
    mkdir "$conf"
fi
set_config AuxiliaryTrigger ','
if [[ $(id -u) -ne 0 ]]; then
    chmod 755 "$(dirname "$conf")"
else
    rmdir "$conf"
    mv "$conf.saved" "$conf"
fi
check_contains save-failed-why 'the settings could not be written' "$(since "$mark")"
check_contains save-failed-kept 'AuxiliaryTrigger=:' "$(cat "$conf")"
keys 'hao;zz'; press space;                 check_entry save-failed-old-trigger "浩"

# From here on every unusable table follows a loaded one, which must not stay in effect.
reload_conf True ';' e2e-own
keys 'hao;zz'; press space;                 check_entry aux-before-missing "浩"
reload_conf True ';' e2e-missing
plain=$(top hao)
keys 'hao;';                                check_entry aux-missing-punct "$plain;"
keys nihao; press space;                    check_entry aux-missing-pinyin "你好"
check_contains aux-missing-why '码表“e2e-missing”缺失或已损坏' "$(cat "$log")"
check_notice aux-missing-notice
described=$(controller GetConfig string:fcitx://config/addon/lingxi)
check_contains aux-choice-listed 'E2E 自测表' "$described"
check_contains aux-choice-missing 'e2e-missing（缺失）' "$described"
set_config AuxiliaryTrigger ';'
check_contains aux-missing-kept 'AuxiliaryTable=e2e-missing' "$(cat "$conf")"

reload_conf True ';' e2e-own
keys 'hao;zz'; press space;                 check_entry aux-reload-applies "浩"
reload_conf True ';' e2e-miscount
plain=$(top hao)
keys 'hao;';                                check_entry aux-miscount-punct "$plain;"
check_contains aux-miscount-why '记录数与元数据不符' "$(cat "$log")"

reload_conf True ';' e2e-own
keys 'hao;zz'; press space;                 check_entry aux-before-unreadable "浩"
reload_conf True ';' e2e-unreadable
plain=$(top hao)
keys 'hao;';                                check_entry aux-unreadable-punct "$plain;"
check_contains aux-unreadable-why '码表“e2e-unreadable”无法载入' "$(cat "$log")"
# Restoring the permission changes neither the size nor the modification time.
chmod 644 "$tables/e2e-unreadable/table.tsv"
set_config AuxiliaryTrigger ';'
keys 'hao;zz'; press space;                 check_entry aux-retry-loads "浩"

# Startup: a fresh fcitx5 applies the saved settings without any configuration call.
write_conf True ';' e2e-own
restart_fcitx
keys 'hao;zz'; press space;                 check_entry aux-startup-applies "浩"

# getConfig must refresh the table description even without a plugin reload.
write_table e2e-added 'E2E 新增表' 2 '号\tqx\n浩\tzz\n'
described=$(controller GetConfig string:fcitx://config/addon/lingxi)
check_contains aux-added-choice 'E2E 新增表' "$described"
mv "$tables/e2e-added" "$work/e2e-removed"
described=$(controller GetConfig string:fcitx://config/addon/lingxi)
check aux-removed-choice absent "$(if [[ $described == *e2e-added* ]]; then echo present; else echo absent; fi)"

# Five fields, including an empty shortcut list and a non-default ordered list.
python3 -I "$here/settings.py" save
restart_fcitx
python3 -I "$here/settings.py" restart
keys 'hao,zz'; press space;                 check_entry aux-restart-trigger "浩"
reload_conf True ';' e2e-own

if [[ -n ${LINGXI_E2E_SETTINGS:-} ]]; then
    # The UI must not affect input when closed, killed or absent. Use a
    # disposable copy so the original binary and resources remain untouched.
    mkdir -p "$work/settings" "$work/settings-home"
    cp -L "$LINGXI_E2E_SETTINGS" "$work/settings/lingxi-settings"
    for signal in TERM KILL; do
        HOME="$work/settings-home" XDG_STATE_HOME="$work/settings-home/state" \
            "$work/settings/lingxi-settings" >"$work/settings.log" 2>&1 &
        settings_pid=$!
        pids+=("$settings_pid")
        for _ in $(seq 100); do
            xdotool search --onlyvisible --pid "$settings_pid" >/dev/null 2>&1 && break
            sleep 0.1
        done
        xdotool search --onlyvisible --pid "$settings_pid" >/dev/null || { cat "$work/settings.log"; exit 1; }
        kill -"$signal" "$settings_pid"
        wait "$settings_pid" 2>/dev/null || true
        xdotool search --sync --name lingxi-e2e windowfocus --sync >/dev/null
        fcitx5-remote -s lingxi
        keys nihao; press space;            check_entry "settings-$signal" "你好"
    done
    rm "$work/settings/lingxi-settings"
    restart_fcitx
    keys nihao; press space;                check_entry settings-removed "你好"
fi

# The real stroke table, placed by hand as a user would. 是 and 事 share the pinyin, so each code
# must pick its own character whatever has been learned.
if [[ -n "${LINGXI_E2E_STROKES:-}" ]]; then
    mkdir -p "$tables/builtin-strokes"
    cp "$LINGXI_E2E_STROKES" "$tables/builtin-strokes/table.tsv"
    python3 -I -c 'import json,sys
metadata = json.load(open(sys.argv[1], encoding="utf-8"))
metadata["source_kind"] = "user_import"
json.dump(metadata, open(sys.argv[2], "w", encoding="utf-8"), ensure_ascii=False)' \
        "$(dirname "$LINGXI_E2E_STROKES")/aux-strokes-metadata.json" "$tables/builtin-strokes/manifest.json"
    set_config AuxiliaryTable builtin-strokes
    keys 'shi;szhhn';                           check_preedit strokes-preedit "shi;szhhn"
    press space;                                check_entry strokes-selects-shi  "是"
    keys 'shi;hszhs'; press space;              check_entry strokes-selects-other "事"
    keys 'hao;szhhz'; press space;              check_entry strokes-selects-hao "号"
    keys nihao; press space;                    check_entry strokes-pinyin "你好"
fi

# Key-path timing of the host (core call + UI update), from the debug log.
percentiles() { # label; reads one integer per line
    sort -n | awk -v label="$1" '{v[NR]=$1} END {if (NR) printf "%s n=%d P50=%dus P95=%dus P99=%dus max=%dus\n",
        label, NR, v[int(NR*0.5+0.5)], v[int(NR*0.95+0.5)], v[int(NR*0.99+0.5)], v[NR]}'
}
if [[ -n "${LINGXI_E2E_DICT:-}" ]]; then
    repo=$(realpath "$here/../../../../..")
    synthetic=$repo/distribution/fixtures/synthetic-v3/release
    served=$work/served
    control=$work/control
    mkdir -p "$control/hold" "$control/fail"
    publish() { python3 -I "$here/make_release.py" "$synthetic" "$(dirname "$base")" "$served/release" "$1"; }
    publish 2026.12.25.1
    python3 -I -u "$repo/apple/shared/Tests/LingxiDictionaryDistributionTests/http_fixture.py" \
        "$served" normal "$control" >"$work/port" 2>/dev/null &
    pids+=($!)
    for _ in $(seq 100); do [[ -s "$work/port" ]] && break; sleep 0.1; done

    # A new user: the same input method list, no dictionary and no settings.
    mkdir -p "$work/fresh/fcitx5"
    cp "$XDG_CONFIG_HOME/fcitx5/profile" "$XDG_CONFIG_HOME/fcitx5/config" "$work/fresh/fcitx5/"
    export XDG_CONFIG_HOME=$work/fresh LINGXI_DICT_COMMAND=$LINGXI_E2E_DICT
    conf=$XDG_CONFIG_HOME/fcitx5/conf/lingxi.conf
    dict=$XDG_CONFIG_HOME/lingxi/dict

    # Without a network: the reason is shown, it is tried once, and keys still reach the application.
    export LINGXI_DICT_TEST_CHANNEL=http://127.0.0.1:9/channel.json
    mark=$(wc -l <"$log")
    restart_fcitx
    wait_new 'lingxi-dict: ' 10 "$mark" || true
    check_notice dict-offline-notice
    keys abc;                                   check_entry dict-offline-keys "abc"
    check dict-offline-once 1 "$(since "$mark" | grep -c 'lingxi-dict: lingxi-dict: ' || true)"

    # The first download, held in the middle.
    export LINGXI_DICT_TEST_CHANNEL=http://127.0.0.1:$(cat "$work/port")/channel.json
    touch "$control/hold/domain.lx"
    mark=$(wc -l <"$log")
    restart_fcitx
    for _ in $(seq 100); do grep -qs domain.lx "$control/requests.log" && break; sleep 0.1; done
    check_notice dict-download-notice
    keys abc;                                   check_entry dict-download-keys "abc"
    rm "$control/hold/domain.lx"
    wait_new 'lingxi: dictionary .*/base/official/' 60 "$mark" || true
    sleep 0.5
    keys nihao; press space;                    check_entry dict-ready-no-restart "你好"
    check dict-required-only "" "$(grep -E '(strokes|moqi|wanxiang)\.tsv' "$control/requests.log" || true)"

    # Auxiliary codes switched on for the first time select the strokes, which are not there yet.
    set_config AuxiliaryEnabled True
    check_contains strokes-default-why '尚未下载，请运行 lingxi-dict install builtin-strokes' \
        "$(since "$mark")"
    check_notice strokes-default-notice
    "$LINGXI_E2E_DICT" install builtin-strokes >"$work/install.log" 2>&1 || cat "$work/install.log"
    fcitx5-remote -s keyboard-us; sleep 0.3; fcitx5-remote -s lingxi; sleep 0.5
    keys 'shi;szhhn'; press space;              check_entry strokes-after-install "是"
    keys 'shi;hszhs'; press space;              check_entry strokes-after-other "事"
    check strokes-in-use-kept refused \
        "$("$LINGXI_E2E_DICT" remove builtin-strokes >/dev/null 2>&1 && echo removed || echo refused)"

    mark=$(wc -l <"$log")
    restart_fcitx
    keys 'shi;szhhn'; press space;              check_entry dict-restart "是"
    check dict-restart-offline 0 "$(since "$mark" | grep -c 'lingxi-dict: ' || true)"

    # A disk that takes no more data: the file size limit fails the write the same way.
    publish 2026.12.25.2
    check dict-write-fails refused "$( (trap '' XFSZ; ulimit -f 2048; "$LINGXI_E2E_DICT" update) \
        >"$work/full.log" 2>&1 && echo installed || echo refused)"
    # The same with a really full file system, where unprivileged mounts are allowed.
    if unshare -rm true 2>/dev/null; then
        mkdir "$work/small"
        XDG_CONFIG_HOME=$work/small unshare -rm sh -c \
            'mount -t tmpfs -o size=1m none "$XDG_CONFIG_HOME" && exec "$1" update' sh "$LINGXI_E2E_DICT" \
            >"$work/full.log" 2>&1 || true
        check_contains dict-disk-full-why '磁盘空间不足' "$(cat "$work/full.log")"
    else
        echo "SKIP dict-disk-full-why     unshare is not permitted"
    fi
    check_contains dict-write-keeps '"active":"2026.12.25.1"' "$(tr -d ' \n' <"$dict/active.json")"
    keys nihao; press space;                    check_entry dict-write-typing "你好"

    # Typing while another process downloads and checks a whole release.
    key_times() { since "$1" | sed -n 's/.*lingxi: key [0-9]* took \([0-9]*\)us core.*/\1/p'; }
    mark=$(wc -l <"$log")
    for _ in $(seq 10); do keys nihao; press space; done
    key_times "$mark" | percentiles "keys, idle        "
    read_entry >/dev/null
    mark=$(wc -l <"$log")
    "$LINGXI_E2E_DICT" update >"$work/update.log" 2>&1 &
    update=$!
    while kill -0 "$update" 2>/dev/null; do keys nihao; press space; done
    wait "$update" || { cat "$work/update.log"; failures=$((failures + 1)); }
    key_times "$mark" | percentiles "keys, updating    "
    read_entry >/dev/null
    fcitx5-remote -s keyboard-us; sleep 0.3; fcitx5-remote -s lingxi; sleep 0.5
    check_contains dict-update-loaded 'base/official/2026.12.25.2/base.lx' "$(since "$mark")"
    keys 'shi;szhhn'; press space;              check_entry strokes-kept-by-update "是"
fi

sed -n 's/.*lingxi: key [0-9]* took \([0-9]*\)us core \([0-9]*\)us.*/\1/p' "$log" | percentiles "key path (core+UI)"
sed -n 's/.*lingxi: key [0-9]* took \([0-9]*\)us core \([0-9]*\)us.*/\2/p' "$log" | percentiles "core call         "
grep -E 'E[0-9]{4}|lingxi: .*(failed|cannot)' "$log" | head -5 || true
exit $((failures > 0))
