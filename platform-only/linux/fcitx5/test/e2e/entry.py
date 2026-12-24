"""GTK3 window with one entry; prints the entry text as JSON when it receives SIGUSR1, toggles
the entry between free text and a password field on SIGUSR2, prints the current preedit on SIGHUP
and quits on SIGTERM. Text reaches it only through the fcitx5 GTK input method module."""

import json
import signal
import sys

import gi

gi.require_version("Gtk", "3.0")
from gi.repository import GLib, Gtk  # noqa: E402

window = Gtk.Window(title="lingxi-e2e")
entry = Gtk.Entry()
window.add(entry)
window.set_default_size(480, 60)
window.connect("destroy", Gtk.main_quit)
window.show_all()
entry.grab_focus()

preedit = ""


def remember_preedit(_entry, text):
    global preedit
    preedit = text


entry.connect("preedit-changed", remember_preedit)


def dump(*_):
    print(json.dumps({"text": entry.get_text()}, ensure_ascii=False), flush=True)
    entry.set_text("")
    return GLib.SOURCE_CONTINUE


def dump_preedit(*_):
    print(json.dumps({"preedit": preedit}, ensure_ascii=False), flush=True)
    return GLib.SOURCE_CONTINUE


def toggle_password(*_):
    password = entry.get_input_purpose() != Gtk.InputPurpose.PASSWORD
    entry.set_input_purpose(Gtk.InputPurpose.PASSWORD if password else Gtk.InputPurpose.FREE_FORM)
    entry.set_visibility(not password)
    print(json.dumps({"password": password}), flush=True)
    return GLib.SOURCE_CONTINUE


GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR1, dump)
GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR2, toggle_password)
GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGHUP, dump_preedit)
GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, Gtk.main_quit)
print("ready", file=sys.stderr, flush=True)
Gtk.main()
