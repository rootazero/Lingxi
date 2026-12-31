use crate::{
    config::{Config, Tree, decode},
    state::{Phase, Settings},
};
use gio::{
    BusType, DBusCallFlags, DBusConnection,
    glib::{self, Variant, variant::ToVariant},
};
use std::time::Duration;

pub const CONFIG_URI: &str = "fcitx://config/addon/lingxi";
const TIMEOUT_MS: i32 = 5000;

pub fn write_body(values: &Tree) -> Variant {
    (CONFIG_URI, values.to_variant()).to_variant()
}

async fn call(bus: &DBusConnection, method: &str, parameters: Variant) -> Result<Variant, String> {
    bus.call_future(
        Some("org.fcitx.Fcitx5"),
        "/controller",
        "org.fcitx.Fcitx.Controller1",
        method,
        Some(&parameters),
        None,
        DBusCallFlags::NO_AUTO_START,
        TIMEOUT_MS,
    )
    .await
    .map_err(|e| e.to_string())
}

async fn read(bus: &DBusConnection) -> Result<Config, String> {
    decode(&call(bus, "GetConfig", (CONFIG_URI,).to_variant()).await?)
}

async fn exchange(settings: &mut Settings, save: bool) -> Result<(), String> {
    let bus = glib::future_with_timeout(
        Duration::from_millis(TIMEOUT_MS as u64),
        gio::bus_get_future(BusType::Session),
    )
    .await
    .map_err(|_| "连接会话总线超时")?
    .map_err(|e| format!("无法连接会话总线：{e}"))?;
    sync_settings(&bus, settings, save).await
}

pub(crate) async fn sync_settings(
    bus: &DBusConnection,
    settings: &mut Settings,
    save: bool,
) -> Result<(), String> {
    settings.read(
        read(bus)
            .await
            .map_err(|e| format!("读取失败：{e}。可使用 fcitx5-configtool"))?,
    );
    if !settings.modified() {
        return Ok(());
    }
    let expected = settings.plan()?;
    if save {
        // SetConfig returns no result. Even a successful call needs a fresh GetConfig.
        let result = match call(bus, "SetConfig", write_body(&expected)).await {
            Ok(_) => read(bus).await,
            Err(error) => Err(error),
        };
        settings.confirm(&expected, result);
    }
    Ok(())
}

// nsh polls UI futures on its engine thread. GIO futures must instead be
// polled on the GTK main context. Return only data to the signal owner.
pub async fn request(mut settings: Settings, save: bool) -> Settings {
    let mut fallback = settings.clone();
    let (send, receive) = futures_channel::oneshot::channel();
    glib::idle_add_once(move || {
        glib::MainContext::default().spawn_local(async move {
            if let Err(reason) = exchange(&mut settings, save).await {
                settings.phase = if matches!(settings.phase, Phase::Unconfirmed(_)) {
                    Phase::Unconfirmed(format!("未确认保存。{reason}"))
                } else {
                    Phase::Failed(reason)
                };
            }
            let _ = send.send(settings);
        });
    });
    receive.await.unwrap_or_else(|_| {
        fallback.phase = Phase::Unconfirmed("会话已断开，请重新读取".into());
        fallback
    })
}
