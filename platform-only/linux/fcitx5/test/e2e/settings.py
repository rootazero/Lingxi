"""Exercise the same typed controller calls as fcitx5-configtool inside run.sh."""
import os
import sys
from pathlib import Path

from gi.repository import Gio, GLib

if os.getenv("LINGXI_E2E_INNER") != "1":
    sys.exit("run only under the private e2e session")

uri = "fcitx://config/addon/lingxi"
bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)


def call(method, params):
    return bus.call_sync(
        "org.fcitx.Fcitx5", "/controller", "org.fcitx.Fcitx.Controller1", method,
        params, None, Gio.DBusCallFlags.NO_AUTO_START, 5000, None,
    )


def read():
    reply = call("GetConfig", GLib.Variant("(s)", (uri,)))
    assert reply.get_type_string() == "(va(sa(sssva{sv})))", reply.get_type_string()
    values, groups = reply.unpack()
    options = {key: (kind, props) for _, group in groups for key, kind, _, _, props in group}
    assert options["VoiceKey"][0] == "List|Key"
    assert options["VoiceHelper"][0] == "String"
    assert options["AuxiliaryEnabled"][0] == "Boolean"
    assert options["AuxiliaryTrigger"][0] == "String"
    assert options["AuxiliaryTable"][0] == "String"
    assert "e2e-own" in options["AuxiliaryTable"][1]["Enum"].values()
    return values


def write(values):
    raw = {key: GLib.Variant("s", value) for key, value in values.items() if key != "VoiceKey"}
    raw["VoiceKey"] = GLib.Variant("a{sv}", {
        i: GLib.Variant("s", value) for i, value in values["VoiceKey"].items()
    })
    call("SetConfig", GLib.Variant("(sv)", (uri, GLib.Variant("a{sv}", raw))))


expected = {
    "VoiceKey": {"0": "Alt+V", "1": "Control+V"}, "VoiceHelper": "",
    "AuxiliaryEnabled": "True", "AuxiliaryTrigger": ",", "AuxiliaryTable": "e2e-own",
}
if sys.argv[1] == "save":
    read()
    write({**expected, "VoiceHelper": "/nonexistent/lingxi-e2e", "VoiceKey": {}})
    empty = read()
    assert not empty.get("VoiceKey") and empty["VoiceHelper"] == "/nonexistent/lingxi-e2e"
    write(expected)
else:
    assert sys.argv[1] == "restart"
actual = read()
for name, value in expected.items():
    assert actual[name] == value, (name, value, actual[name])
ini = (Path(os.environ["XDG_CONFIG_HOME"]) / "fcitx5/conf/lingxi.conf").read_text()
for line in ("VoiceHelper=", "AuxiliaryEnabled=True", "AuxiliaryTrigger=,", "AuxiliaryTable=e2e-own",
             "[VoiceKey]", "0=Alt+V", "1=Control+V"):
    assert line in ini.splitlines(), line
