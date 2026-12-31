use super::{config::*, dbus::*, state::*};
use gio::glib::{Variant, variant::ToVariant};

fn numbered(entries: &[&str]) -> Variant {
    entries
        .iter()
        .enumerate()
        .map(|(i, key)| (i.to_string(), key.to_variant()))
        .collect::<Tree>()
        .to_variant()
}

fn reply() -> Variant {
    let mut values = Tree::new();
    let mut options = Vec::new();
    for (key, kind, value) in [
        ("VoiceKey", "List|Key", numbered(&["Alt+V", "Control+V"])),
        ("VoiceHelper", "String", "".to_variant()),
        ("AuxiliaryEnabled", "Boolean", "True".to_variant()),
        ("AuxiliaryTrigger", "String", ";".to_variant()),
        ("AuxiliaryTable", "String", "own".to_variant()),
        ("Future", "NewKind", numbered(&["unknown"])),
    ] {
        let mut properties = Tree::new();
        if key == "AuxiliaryTable" {
            properties.insert("Enum".into(), numbered(&["", "own", "download"]));
            properties.insert(
                "EnumI18n".into(),
                numbered(&["未选择", "自定义", "码表（未下载）"]),
            );
        }
        options.push((
            key.to_string(),
            kind.to_string(),
            format!("标题{key}"),
            value.clone(),
            properties,
        ));
        values.insert(key.into(), value);
    }
    (values.to_variant(), vec![("Config", options)]).to_variant()
}

fn config() -> Config {
    decode(&reply()).unwrap()
}

#[test]
fn controller_values_and_description_round_trip() {
    assert_eq!(reply().type_().as_str(), "(va(sa(sssva{sv})))");
    let config = config();
    assert_eq!(config.fields["VoiceHelper"].label, "标题VoiceHelper");
    assert_eq!(config.fields["VoiceHelper"].value, "");
    assert_eq!(config.fields["VoiceKey"].value, "Alt+V\nControl+V");
    assert_eq!(
        config.fields["AuxiliaryTable"].choices[1],
        ("own".into(), "自定义".into())
    );
    assert!(!config.fields["Future"].editable());
    let body = write_body(&config.values);
    assert_eq!(body.type_().as_str(), "(sv)");
    let (uri, values) = body.get::<(String, Variant)>().unwrap();
    assert_eq!(uri, CONFIG_URI);
    assert_eq!(values.get::<Tree>().unwrap(), config.values);
}

#[test]
fn malformed_descriptions_fail_closed() {
    assert!(decode(&"unexpected".to_variant()).is_err());
    let (values, mut groups) = reply().get::<Reply>().unwrap();
    groups[0].1[4].4.clear();
    let cfg = decode(&(values.clone(), groups.clone()).to_variant()).unwrap();
    assert!(!cfg.fields["AuxiliaryTable"].editable());
    assert!(cfg.warning().unwrap().contains("无法确认码表"));
    groups[0].1[1].1 = "Unsupported".into();
    assert!(
        !decode(&(values.clone(), groups.clone()).to_variant())
            .unwrap()
            .fields["VoiceHelper"]
            .editable()
    );
    groups.clear();
    assert!(decode(&(values, groups).to_variant()).is_err());
}

#[test]
fn unrecognized_voice_key_type_is_preserved_verbatim() {
    let (values, mut groups) = reply().get::<Reply>().unwrap();
    groups[0].1[0].1 = "FutureKeyType".into();
    let mut values = values.get::<Tree>().unwrap();
    values.insert("VoiceKey".into(), "opaque".to_variant());
    let config = decode(&(values.to_variant(), groups).to_variant()).unwrap();
    assert!(!config.fields["VoiceKey"].editable());
    assert!(config.matches(&values));
}

#[test]
fn malformed_config_trees_return_errors() {
    let (values, groups) = reply().get::<Reply>().unwrap();
    let wrong_type = ["Alt+V"].to_variant();
    let mut tree = values.get::<Tree>().unwrap();
    tree.insert("VoiceKey".into(), wrong_type.clone());
    assert!(decode(&(tree.to_variant(), &groups).to_variant()).is_err());
    assert!(decode(&(wrong_type.clone(), &groups).to_variant()).is_err());
    assert!(decode(&(values.clone(), vec!["wrong group"]).to_variant()).is_err());
    for name in ["Enum", "EnumI18n"] {
        let mut bad = groups.clone();
        bad[0].1[4].4.insert(name.into(), wrong_type.clone());
        assert!(decode(&(values.clone(), bad).to_variant()).is_err());
    }
}

#[test]
fn shortcut_readback_uses_indices_instead_of_dictionary_order() {
    use gio::glib::variant::DictEntry;
    let expected = config().values;
    let reversed = [
        DictEntry::new("1", "Control+V".to_variant()),
        DictEntry::new("0", "Alt+V".to_variant()),
    ]
    .to_variant();
    assert_ne!(reversed, expected["VoiceKey"]);
    let (_, groups) = reply().get::<Reply>().unwrap();
    let mut actual = expected.clone();
    actual.insert("VoiceKey".into(), reversed);
    let after = decode(&(actual.to_variant(), groups).to_variant()).unwrap();
    assert!(after.matches(&expected));
    actual.insert("VoiceKey".into(), numbered(&["Control+V", "Alt+V"]));
    assert!(!after.matches(&actual));
}

#[test]
fn shortcuts_keep_numeric_order_and_allow_empty_list() {
    let keys = (0..12)
        .map(|n| format!("Control+F{}", n + 1))
        .collect::<Vec<_>>()
        .join("\n");
    let mut settings = Settings::default();
    settings.read(config());
    for text in [keys.as_str(), ""] {
        settings.edit("VoiceKey", text);
        let merged = settings.plan().unwrap();
        let (_, groups) = reply().get::<Reply>().unwrap();
        let after = decode(&(merged.to_variant(), groups).to_variant()).unwrap();
        assert_eq!(after.fields["VoiceKey"].value, text);
    }
}

#[test]
fn triggers_match_plugin_and_enabled_settings_require_a_valid_key() {
    for c in 0u8..=127 {
        assert_eq!(
            valid_trigger(&(c as char).to_string()),
            c.is_ascii_punctuation() && c != b'\''
        );
    }
    for bad in ["", "；", "ab", "!!"] {
        assert!(!valid_trigger(bad));
    }
    let mut settings = Settings::default();
    settings.read(with("AuxiliaryTrigger", "a"));
    settings.edit("VoiceHelper", "/other");
    assert!(!settings.can_save());
    settings.edit("AuxiliaryEnabled", "False");
    assert_eq!(
        settings.plan().unwrap()["AuxiliaryTrigger"],
        "a".to_variant()
    );
    settings.edit("AuxiliaryTrigger", "b");
    assert!(settings.plan().is_err());
}

#[test]
fn disabled_legacy_key_is_preserved_until_enabling() {
    let (_, groups) = reply().get::<Reply>().unwrap();
    let mut values = with("AuxiliaryTrigger", "a").values;
    values.insert("AuxiliaryEnabled".into(), "False".to_variant());
    let mut settings = Settings::default();
    settings.read(decode(&(values.to_variant(), groups).to_variant()).unwrap());
    settings.edit("VoiceHelper", "/other");
    assert_eq!(
        settings.plan().unwrap()["AuxiliaryTrigger"],
        "a".to_variant()
    );
    settings.edit("AuxiliaryEnabled", "True");
    assert!(settings.plan().is_err());
    settings.edit("AuxiliaryTrigger", "!");
    assert!(settings.can_save());
}

fn with(key: &str, value: &str) -> Config {
    let (values, groups) = reply().get::<Reply>().unwrap();
    let mut values = values.get::<Tree>().unwrap();
    values.insert(key.to_owned(), value.to_variant());
    decode(&(values.to_variant(), groups).to_variant()).unwrap()
}

#[test]
fn settings_window_refocus_requests_a_read() {
    use nsh_core::{
        ApproxTextEngine, Bounds, Command, Core, EventKind, EventPayload, MountItem,
        desktop::{DesktopCommand, WindowEvent, WindowMode, WindowPlacement, WindowState},
        element::{Environment, Root},
        geometry::point,
        platform::Os,
        prelude::*,
    };
    use std::cell::Cell;

    thread_local! {
        static READS: Cell<u32> = const { Cell::new(0) };
    }
    #[component]
    fn TestSettings() -> impl IntoElement {
        crate::ui::settings_app(|_, save| {
            assert!(!save);
            READS.set(READS.get() + 1);
        })
    }

    let viewport = size(px(520.), px(640.));
    let mut core = Core::new(ApproxTextEngine, viewport);
    core.set_environment(Environment {
        os: Os::Linux,
        ..Default::default()
    });
    core.mount_root(&Root::of::<TestSettings>());
    let batch = core.commit().unwrap();
    let id = batch
        .items
        .iter()
        .find_map(|item| match item {
            MountItem::Command {
                id,
                command: Command::Desktop(command),
            } if matches!(&**command, DesktopCommand::OpenWindow(open) if open.options.id == "main") => {
                Some(*id)
            }
            _ => None,
        })
        .unwrap();
    let bounds = Bounds::new(point(px(0.), px(0.)), viewport);
    let mut state = WindowState::new(bounds, WindowPlacement::new(WindowMode::Normal, bounds));
    for (focused, reads) in [
        (true, 1),
        (false, 1),
        (true, 2),
        (true, 2),
        (false, 2),
        (true, 3),
    ] {
        state.focused = focused;
        let event = WindowEvent::State(Box::new(state));
        core.component_event(
            id,
            EventKind::Window,
            &EventPayload::Window(Box::new(event)),
        );
        assert_eq!(READS.get(), reads);
    }
}

#[test]
fn clean_refocus_advances_the_edit_baseline() {
    let mut settings = Settings::default();
    settings.read(config());
    settings.read(with("AuxiliaryTrigger", "!"));
    settings.edit("AuxiliaryTrigger", ",");
    assert!(settings.plan().is_ok());
    settings.edit("AuxiliaryTrigger", "!");
    assert!(!settings.modified());
}

#[test]
fn merge_preserves_unknown_subtrees_and_blocks_conflicts_until_cancel() {
    let mut settings = Settings::default();
    settings.read(config());
    settings.edit("VoiceHelper", "/my/helper");
    settings.edit("Future", "replace");
    settings.read(with("AuxiliaryTrigger", "-"));
    let merged = settings.plan().unwrap();
    assert_eq!(merged["Future"], numbered(&["unknown"]));
    assert_eq!(merged["AuxiliaryTrigger"], "-".to_variant());
    assert_eq!(merged["VoiceHelper"], "/my/helper".to_variant());
    settings.read(with("VoiceHelper", "/another"));
    assert!(settings.plan().is_err());
    assert_eq!(settings.value("VoiceHelper"), "/my/helper");
    settings.cancel();
    assert!(!settings.modified());
    assert_eq!(settings.value("VoiceHelper"), "/another");
}

#[test]
fn missing_and_unavailable_tables_are_kept_and_explained() {
    for (id, warning) in [
        ("missing", "码表缺失或未下载"),
        ("download", "码表缺失或未下载"),
        ("", "未选择码表"),
    ] {
        let config = with("AuxiliaryTable", id);
        assert!(config.warning().unwrap().contains(warning));
        assert!(
            config.fields["AuxiliaryTable"]
                .choices
                .iter()
                .any(|(key, _)| key == id)
        );
        let mut settings = Settings::default();
        settings.read(config);
        settings.edit("VoiceHelper", "/new");
        assert_eq!(settings.plan().unwrap()["AuxiliaryTable"], id.to_variant());
    }
    assert!(config().warning().unwrap().contains("无法确认码表"));
    assert!(with("AuxiliaryEnabled", "False").warning().is_none());
}

#[test]
fn no_blind_retry_after_timeout_disconnect_or_readback_mismatch() {
    let mut settings = Settings::default();
    settings.read(config());
    settings.edit("VoiceHelper", "/other");
    let expected = settings.plan().unwrap();
    for result in [
        Err("timeout".into()),
        Err("disconnected".into()),
        Ok(config()),
    ] {
        settings.confirm(&expected, result);
        assert!(matches!(settings.phase, Phase::Unconfirmed(_)));
        assert!(settings.modified());
        assert_eq!(settings.value("VoiceHelper"), "/other");
    }
    settings.confirm(&expected, Ok(with("VoiceHelper", "/other")));
    assert_eq!(settings.phase, Phase::Saved);
    assert!(!settings.modified());
}

#[test]
fn empty_voice_keys_accept_empty_rawconfig_leaf_on_readback() {
    let mut settings = Settings::default();
    settings.read(config());
    settings.edit("VoiceKey", "");
    let expected = settings.plan().unwrap();
    settings.confirm(&expected, Ok(with("VoiceKey", "")));
    assert_eq!(settings.phase, Phase::Saved);
}

#[test]
fn removed_table_cannot_be_silently_selected() {
    let mut settings = Settings::default();
    settings.read(config());
    settings.edit("AuxiliaryTable", "download");
    assert!(settings.can_save());
    let (values, mut groups) = reply().get::<Reply>().unwrap();
    groups[0].1[4]
        .4
        .insert("Enum".into(), numbered(&["", "own"]));
    settings.read(decode(&(values, groups).to_variant()).unwrap());
    assert!(!settings.can_save());
    assert_eq!(settings.value("AuxiliaryTable"), "download");
}

#[test]
fn repeated_save_and_cancel_do_not_replace_pending_edits() {
    let mut settings = Settings::default();
    settings.read(config());
    settings.edit("VoiceHelper", "/path");
    settings.phase = Phase::Saving;
    assert!(!settings.can_save());
    settings.cancel();
    settings.edit("VoiceHelper", "/other");
    assert_eq!(settings.value("VoiceHelper"), "/path");
    let expected = settings.plan().unwrap();
    settings.confirm(&expected, Err("timeout".into()));
    assert!(!settings.can_save());
    settings.read(config());
    assert!(settings.can_save());
}

#[test]
fn disconnected_bus_keeps_draft() {
    // Use a child process with an isolated bus address, never the user's bus.
    const ADDRESS: &str = "unix:path=/dev/null/lingxi-test-bus";
    if std::env::var("DBUS_SESSION_BUS_ADDRESS").as_deref() != Ok(ADDRESS) {
        let result = std::process::Command::new(std::env::current_exe().unwrap())
            .env("DBUS_SESSION_BUS_ADDRESS", ADDRESS)
            .args(["--exact", "tests::disconnected_bus_keeps_draft"])
            .output()
            .unwrap();
        assert!(
            result.status.success(),
            "{} {}",
            String::from_utf8_lossy(&result.stdout),
            String::from_utf8_lossy(&result.stderr)
        );
        return;
    }
    let mut settings = Settings::default();
    settings.read(config());
    settings.edit("VoiceHelper", "/path");
    let after = gio::glib::MainContext::default().block_on(request(settings, true));
    assert!(matches!(after.phase, Phase::Failed(_)));
    assert_eq!(after.value("VoiceHelper"), "/path");
    let mut retry = after;
    retry.phase = Phase::Unconfirmed("timeout".into());
    let retry = gio::glib::MainContext::default().block_on(request(retry, false));
    assert!(matches!(retry.phase, Phase::Unconfirmed(_)));
    assert!(!retry.can_save());
}

// Exercise the actual GIO codec and asynchronous controller calls on a
// private socket pair. No desktop session or installed input method is used.
#[cfg(unix)]
#[test]
fn isolated_gio_exchange_reads_merges_writes_and_checks_once() {
    use gio::{DBusConnection, DBusConnectionFlags as Flags, DBusNodeInfo, Socket, prelude::*};
    use std::{cell::RefCell, os::unix::net::UnixStream, rc::Rc};
    const CONTROLLER: &str = r#"<node><interface name="org.fcitx.Fcitx.Controller1">
        <method name="GetConfig"><arg type="s" direction="in"/><arg type="v" direction="out"/><arg type="a(sa(sssva{sv}))" direction="out"/></method>
        <method name="SetConfig"><arg type="s" direction="in"/><arg type="v" direction="in"/></method>
        </interface></node>"#;
    let context = gio::glib::MainContext::new();
    context.block_on(async {
        let (a, b) = UnixStream::pair().unwrap();
        let server = Socket::from_fd(a.into())
            .unwrap()
            .connection_factory_create_connection();
        let client = Socket::from_fd(b.into())
            .unwrap()
            .connection_factory_create_connection();
        let server = context.spawn_local(DBusConnection::new_future(
            &server,
            Some(&gio::dbus_generate_guid()),
            Flags::AUTHENTICATION_SERVER,
            None,
        ));
        let client = DBusConnection::new_future(&client, None, Flags::AUTHENTICATION_CLIENT, None)
            .await
            .unwrap();
        let server = server.await.unwrap().unwrap();
        let iface = DBusNodeInfo::for_xml(CONTROLLER)
            .unwrap()
            .lookup_interface("org.fcitx.Fcitx.Controller1")
            .unwrap();
        let values = Rc::new(RefCell::new(with("AuxiliaryTrigger", "-").values));
        let calls = Rc::new(RefCell::new(Vec::new()));
        let history = calls.clone();
        let current = values.clone();
        let registration = server
            .register_object("/controller", &iface)
            .method_call(move |_, _, _, _, method, args, invocation| {
                history
                    .borrow_mut()
                    .push((method.to_owned(), args.child_get::<String>(0)));
                if method == "GetConfig" {
                    let (_, groups) = reply().get::<Reply>().unwrap();
                    invocation
                        .return_value(Some(&(current.borrow().to_variant(), groups).to_variant()));
                } else {
                    *current.borrow_mut() = args.child_get::<Variant>(1).get::<Tree>().unwrap();
                    invocation.return_value(None);
                }
            })
            .build()
            .unwrap();
        let mut settings = Settings::default();
        settings.read(config());
        settings.edit("VoiceHelper", "/new");
        sync_settings(&client, &mut settings, true).await.unwrap();
        assert_eq!(settings.phase, Phase::Saved);
        assert_eq!(values.borrow()["VoiceHelper"], "/new".to_variant());
        assert_eq!(values.borrow()["AuxiliaryTrigger"], "-".to_variant());
        assert_eq!(values.borrow()["Future"], numbered(&["unknown"]));
        settings.edit("VoiceHelper", "/mine");
        assert!(settings.can_save());
        values
            .borrow_mut()
            .insert("AuxiliaryTrigger".into(), "a".to_variant());
        assert!(sync_settings(&client, &mut settings, true).await.is_err());
        assert_eq!(settings.value("VoiceHelper"), "/mine");
        assert_eq!(values.borrow()["VoiceHelper"], "/new".to_variant());
        values
            .borrow_mut()
            .insert("AuxiliaryTrigger".into(), "-".to_variant());
        values
            .borrow_mut()
            .insert("VoiceHelper".into(), "/theirs".to_variant());
        assert!(sync_settings(&client, &mut settings, true).await.is_err());
        assert_eq!(
            *calls.borrow(),
            [
                "GetConfig",
                "SetConfig",
                "GetConfig",
                "GetConfig",
                "GetConfig"
            ]
            .map(|method| (method.to_string(), CONFIG_URI.to_string()))
        );
        server.unregister_object(registration).unwrap();
        client.close_future().await.unwrap();
    });
}
