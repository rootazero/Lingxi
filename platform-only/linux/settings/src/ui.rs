use crate::{
    config::{Config, Field, Kind},
    dbus,
    state::{Phase, Settings},
};
use nsh_base::theme;
use nsh_core::element::{
    desktop::{current_window, window},
    input, scroll,
};
use nsh_core::prelude::*;

#[component]
pub fn App() -> impl IntoElement {
    settings_app(refresh)
}

pub(super) fn settings_app(
    refresh: impl Fn(Signal<Settings>, bool) + Copy + 'static,
) -> impl IntoElement {
    let settings = signal(Settings::default());
    refresh(settings, false);
    effect(move || {
        let state = settings.get();
        match &state.phase {
            Phase::Failed(reason) | Phase::Unconfirmed(reason) => {
                announce_for_accessibility(reason.clone())
            }
            Phase::Ready if state.modified() => {
                if let Err(reason) = state.plan() {
                    announce_for_accessibility(reason);
                }
            }
            _ => {}
        }
    });
    window()
        .id("main")
        .title("灵犀设置")
        .default_size(size(px(520.), px(640.)))
        .content(move || {
            current_window().on_focus_change(move |focused| {
                if focused {
                    refresh(settings, false);
                }
            });
            // Keep inputs mounted while typing, including multiline shortcuts.
            let config = computed(move || settings.get().latest);
            view()
                .flex_1()
                .flex_col()
                .p_4()
                .gap_3()
                .bg(move || theme().background)
                .text_color(move || theme().foreground)
                .child(
                    scroll()
                        .flex_1()
                        .child(dynamic(move || form(&config.get(), settings))),
                )
                .child(dynamic(move || status(&settings.get())))
                .child(
                    view()
                        .flex_row()
                        .gap_3()
                        .child(
                            button("保存", move || refresh(settings, true))
                                .disabled(move || !settings.get().can_save()),
                        )
                        .child(
                            button("取消", move || settings.update(Settings::cancel))
                                .disabled(move || settings.get().busy()),
                        )
                        .child(
                            button("重新读取", move || refresh(settings, false))
                                .disabled(move || settings.get().busy()),
                        ),
                )
        })
}

fn refresh(settings: Signal<Settings>, save: bool) {
    let state = settings.get();
    if state.busy() || (save && !state.can_save()) {
        return;
    }
    settings.update(|s| s.phase = if save { Phase::Saving } else { Phase::Reading });
    spawn(async move {
        settings.set(dbus::request(state, save).await);
    });
}

fn form(config: &Config, settings: Signal<Settings>) -> View {
    let mut content = view().flex_col().gap_4();
    for (title, keys) in [
        ("语音", &["VoiceKey", "VoiceHelper"][..]),
        (
            "辅助码",
            &["AuxiliaryEnabled", "AuxiliaryTrigger", "AuxiliaryTable"][..],
        ),
    ] {
        let mut group = view()
            .flex_col()
            .gap_3()
            .p_4()
            .rounded(px(12.))
            .bg(move || theme().card)
            .child(
                text(title)
                    .text_size(px(17.))
                    .text_color(move || theme().card_foreground),
            );
        for &key in keys {
            if let Some(field) = config.fields.get(key) {
                group = group.child(row(key, field, settings));
            }
        }
        content = content.child(group);
    }
    for (key, field) in &config.fields {
        if matches!(
            key.as_str(),
            "VoiceKey" | "VoiceHelper" | "AuxiliaryEnabled" | "AuxiliaryTrigger" | "AuxiliaryTable"
        ) {
            continue;
        }
        content = content.child(text(format!("{}（只读）  {}", field.label, field.value)));
    }
    content
}

fn row(key: &'static str, field: &Field, settings: Signal<Settings>) -> View {
    let label = &field.label;
    let mut column = view().flex_col().gap_2().child(text(label.clone()));
    if !field.editable() {
        return column.child(text(format!("{}（只读）", field.value)));
    }
    match field.kind {
        Kind::Switch => column.child(
            view()
                .flex_row()
                .gap_2()
                .child(choice(settings, key, label, "True", "开启"))
                .child(choice(settings, key, label, "False", "关闭")),
        ),
        Kind::Table => {
            for (id, name) in &field.choices {
                column = column.child(choice(settings, key, label, id, name));
            }
            column
        }
        Kind::Shortcut | Kind::Trigger | Kind::Path => {
            let multiline = field.kind == Kind::Shortcut;
            if multiline {
                column = column.child(text("每行一个快捷键，清空全部可禁用快捷键"));
            }
            column.child(
                view()
                    .p_2()
                    .rounded(px(8.))
                    .bg(move || theme().input)
                    .child(
                        input()
                            .multiline(multiline)
                            .label(label.clone())
                            .min_h(px(if multiline { 72. } else { 28. }))
                            .disabled(move || settings.get().locked())
                            .value(move || settings.get().value(key))
                            .on_change(move |new: &str| {
                                settings.update(|state| state.edit(key, new))
                            }),
                    ),
            )
        }
        Kind::Unknown => column,
    }
}

fn choice(
    settings: Signal<Settings>,
    key: &'static str,
    label: &str,
    id: &str,
    name: &str,
) -> View {
    let value = id.to_owned();
    let chosen = value.clone();
    let selected = computed(move || settings.get().value(key) == chosen);
    button(name, move || settings.update(|s| s.edit(key, &value)))
        .label(format!("{label} {name}"))
        .disabled(move || settings.get().locked())
        .accessibility_state(move || AccessibilityState {
            selected: selected.get(),
            ..Default::default()
        })
        .bg(move || {
            if selected.get() {
                theme().primary
            } else {
                theme().muted
            }
        })
        .text_color(move || {
            if selected.get() {
                theme().primary_foreground
            } else {
                theme().foreground
            }
        })
}

fn button(label: &str, action: impl Fn() + 'static) -> View {
    view()
        .px_3()
        .py_2()
        .rounded(px(8.))
        .bg(move || theme().primary)
        .text_color(move || theme().primary_foreground)
        .role(AccessibilityRole::Button)
        .focusable(true)
        .focus(|style| style.border_2().border_color(theme().ring))
        .disabled_style(|style| style.opacity(0.5))
        .active(|style| style.opacity(0.7))
        .on_press(action)
        .label(label.to_owned())
        .child(text(label.to_owned()))
}

fn status(state: &Settings) -> View {
    let (message, error) = match &state.phase {
        Phase::Reading => ("正在读取设置…".to_owned(), false),
        Phase::Ready if state.modified() => match state.plan() {
            Ok(_) => ("有未保存的修改".into(), false),
            Err(error) => (error, true),
        },
        Phase::Ready => (String::new(), false),
        Phase::Saving => ("正在保存…".into(), false),
        Phase::Saved => ("设置已保存".into(), false),
        Phase::Failed(reason) | Phase::Unconfirmed(reason) => (reason.clone(), true),
    };
    let mut column =
        view()
            .flex_col()
            .gap_1()
            .child(text(message.clone()).label(message).text_color(move || {
                if error {
                    theme().destructive
                } else {
                    theme().muted_foreground
                }
            }));
    if let Some(warning) = state.latest.warning() {
        column = column.child(text(warning));
    }
    column
}
