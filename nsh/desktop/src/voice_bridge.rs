//! NSH borrows the serial host only before/after awaiting an owned native signal.
use super::{DesktopHost, NativeHost};
use lingxi_windows::ai::PrivacyFact;
use lingxi_windows::voice::{VoiceError, VoiceEventWait, VoiceSession, VoiceTicket};
use nsh_core::prelude::*;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

static NEXT_BRIDGE: AtomicU64 = AtomicU64::new(1);

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct VoiceStateObject {
    pub session: String,
    pub generation: String,
    pub stage: String,
    pub language: String,
    pub availability: String,
    pub recording: bool,
    pub partial: String,
    pub final_text: String,
    pub ticket: String,
    pub error: String,
}

fn empty(stage: &str) -> VoiceStateObject {
    VoiceStateObject {
        session: String::new(),
        generation: "0".into(),
        stage: stage.into(),
        language: "简体中文 zh-CN（仅支持已安装的本地桌面识别器）".into(),
        availability: "尚未验证语言模型、设备和权限；开始后由原生识别器验证".into(),
        recording: false,
        partial: String::new(),
        final_text: String::new(),
        ticket: String::new(),
        error: String::new(),
    }
}

fn error_text(error: VoiceError) -> &'static str {
    match error {
        VoiceError::Disabled => "语音输入已关闭",
        VoiceError::Busy => "已有语音会话、待确认文本或事件等待；请先停止或取消",
        VoiceError::Permission => "系统拒绝访问；请检查麦克风权限",
        VoiceError::RecognizerUnavailable => {
            "指定的简体中文桌面识别器未安装或无法加载；不会改用在线识别"
        }
        VoiceError::MicrophoneUnavailable => "麦克风不可用或无法连接；请检查设备和系统设置",
        VoiceError::Privacy => "目标隐私状态不允许录音",
        VoiceError::Deadline => "语音会话已达到时限，请重新开始",
        VoiceError::Cancelled => "语音已取消",
        VoiceError::Disposed => "语音宿主已关闭",
        VoiceError::InvalidSession => "语音会话或确认票据已失效，请重新开始",
        VoiceError::TextLimit => "识别文本超过本次长度限制",
        VoiceError::EventPayload => "原生识别事件格式无效",
        VoiceError::Exhausted => "语音身份已耗尽，请重启应用",
        VoiceError::InvalidPcm => "音频格式无效",
        VoiceError::Native => "原生语音操作失败；设备、模型或录音启动尚未验证成功",
    }
}

struct Session {
    token: String,
    native: VoiceSession,
    ticket: Option<VoiceTicket>,
    waiting: bool,
}

pub struct VoiceBridge {
    id: u64,
    sequence: u64,
    active: Option<Session>,
    view: VoiceStateObject,
}

impl Default for VoiceBridge {
    fn default() -> Self {
        Self {
            id: NEXT_BRIDGE
                .try_update(Ordering::Relaxed, Ordering::Relaxed, |id| id.checked_add(1))
                .unwrap_or(0),
            sequence: 0,
            active: None,
            view: empty("idle"),
        }
    }
}

impl VoiceBridge {
    pub fn has_session(&self) -> bool {
        self.active.is_some()
    }

    pub fn snapshot(&mut self, host: &mut NativeHost) -> VoiceStateObject {
        let Some(active) = self.active.as_mut() else {
            return self.view.clone();
        };
        let Some(update) = host.voice_update(active.native, host.ai_now_ms()) else {
            let session = active.token.clone();
            self.active = None;
            self.view = empty("cancelled");
            self.view.session = session;
            self.view.error = "语音已失效：焦点、配置、输出或宿主已变化".into();
            return self.view.clone();
        };
        active.ticket = update.preview.ticket();
        self.view.session = active.token.clone();
        self.view.generation = update.generation.to_string();
        self.view.stage = update.stage.into();
        self.view.recording = update.stage == "capturing";
        self.view.partial = update.preview.partial().into();
        self.view.final_text = update.preview.final_text().unwrap_or_default().into();
        self.view.ticket = if active.ticket.is_some() {
            format!("{}:final", active.token)
        } else {
            String::new()
        };
        self.view.error = update.error.map(error_text).unwrap_or_default().into();
        if let Some(language) = update.language {
            self.view.language = format!("简体中文 {language}");
            self.view.availability = "简体中文本地桌面识别器已加载".into();
        }
        if update.stage == "failed" {
            self.view.availability = "原生识别不可用；请查看错误原因".into();
        }
        if update.stage == "completed" && self.view.ticket.is_empty() {
            self.view.error = "未识别到可插入文本，请重新录音".into();
        }
        self.view.clone()
    }

    pub fn without_foreground(&mut self, host: &mut NativeHost) -> VoiceStateObject {
        self.close(host);
        self.view.error = "仅可在已验证的灵犀输入预览中录音或插入".into();
        self.view.clone()
    }

    pub fn start(&mut self, host: &mut NativeHost) -> VoiceStateObject {
        self.snapshot(host);
        let Some(sequence) = self.sequence.checked_add(1).filter(|_| self.id != 0) else {
            return self.rejected(VoiceError::Exhausted);
        };
        let result = host.start_voice_microphone(
            sequence,
            PrivacyFact::KnownNonSensitive,
            Instant::now() + Duration::from_secs(60),
            host.ai_now_ms(),
        );
        match result {
            Ok(native) => {
                self.sequence = sequence;
                self.view = empty("preparing");
                self.active = Some(Session {
                    token: format!("{}:{}", self.id, sequence),
                    native,
                    ticket: None,
                    waiting: false,
                });
                self.snapshot(host)
            }
            Err(error) => {
                if self.active.is_some() {
                    return self.rejected(error);
                }
                self.view = empty("failed");
                self.view.error = error_text(error).into();
                self.view.availability = "原生识别未能启动".into();
                self.view.clone()
            }
        }
    }

    fn rejected(&self, error: VoiceError) -> VoiceStateObject {
        VoiceStateObject {
            error: error_text(error).into(),
            ..self.view.clone()
        }
    }

    pub fn finish(&mut self, host: &mut NativeHost, token: &str) -> VoiceStateObject {
        if let Some(active) = self.active.as_ref().filter(|s| s.token == token) {
            host.finish_synthetic_voice(active.native, host.ai_now_ms());
            return self.snapshot(host);
        }
        self.rejected(VoiceError::InvalidSession)
    }

    pub fn cancel(&mut self, host: &mut NativeHost, token: &str) -> VoiceStateObject {
        if !self.active.as_ref().is_some_and(|s| s.token == token) {
            return self.rejected(VoiceError::InvalidSession);
        }
        self.close(host)
    }

    pub fn close(&mut self, host: &mut NativeHost) -> VoiceStateObject {
        let session = self.active.take();
        if let Some(active) = &session {
            host.cancel_synthetic_voice(active.native, host.ai_now_ms());
        }
        self.view = empty("cancelled");
        self.view.session = session.map(|s| s.token).unwrap_or_default();
        self.view.clone()
    }

    pub fn confirm(&mut self, host: &mut NativeHost, ticket: &str) -> VoiceStateObject {
        self.snapshot(host);
        if ticket.is_empty() || ticket != self.view.ticket {
            return self.rejected(VoiceError::InvalidSession);
        }
        let Some(native) = self.active.as_mut().and_then(|s| s.ticket.take()) else {
            return self.rejected(VoiceError::InvalidSession);
        };
        let inserted = host.confirm_voice(native);
        self.active = None;
        let session = self.view.session.clone();
        self.view = empty(if inserted { "confirmed" } else { "failed" });
        self.view.session = session;
        if !inserted {
            self.view.error = "原生确认未能插入；票据已消费，请重新识别".into();
        }
        self.view.clone()
    }

    fn prepare(
        &mut self,
        host: &mut NativeHost,
        token: &str,
        generation: &str,
    ) -> Result<(VoiceSession, VoiceEventWait), VoiceStateObject> {
        if !self.active.as_ref().is_some_and(|s| s.token == token) {
            return Err(self.rejected(VoiceError::InvalidSession));
        }
        let Ok(generation) = generation.parse::<u64>() else {
            return Err(self.rejected(VoiceError::InvalidSession));
        };
        let view = self.snapshot(host);
        if !matches!(
            view.stage.as_str(),
            "preparing" | "capturing" | "finalizing"
        ) && view.ticket.is_empty() {
            return Err(view);
        }
        let active = self.active.as_mut().expect("active snapshot");
        if active.waiting {
            return Err(self.rejected(VoiceError::Busy));
        }
        match host.wait_for_voice_event(active.native, generation) {
            Ok(wait) => {
                active.waiting = true;
                Ok((active.native, wait))
            }
            Err(error) => Err(self.rejected(error)),
        }
    }

    fn complete(
        &mut self,
        host: &mut NativeHost,
        session: VoiceSession,
        token: &str,
        result: Result<u64, VoiceError>,
    ) -> VoiceStateObject {
        if !self
            .active
            .as_ref()
            .is_some_and(|s| s.native == session && s.token == token && s.waiting)
        {
            return VoiceStateObject {
                session: token.into(),
                error: error_text(VoiceError::InvalidSession).into(),
                ..empty("cancelled")
            };
        }
        self.active.as_mut().expect("same session").waiting = false;
        match result {
            Ok(generation) => {
                let view = self.snapshot(host);
                if view
                    .generation
                    .parse::<u64>()
                    .is_ok_and(|current| current >= generation)
                    || view.stage == "cancelled"
                {
                    return view;
                }
                self.close(host);
                self.view.error = error_text(VoiceError::InvalidSession).into();
            }
            Err(error) => {
                self.close(host);
                self.view.stage = if error == VoiceError::Cancelled {
                    "cancelled"
                } else {
                    "failed"
                }
                .into();
                self.view.error = error_text(error).into();
            }
        }
        self.view.clone()
    }
}

pub async fn next_event(
    this: Instance<DesktopHost>,
    token: String,
    generation: String,
) -> VoiceStateObject {
    let prepared = this.with_mut(|s| {
        if !super::window_input::verified_workbench_target(None) {
            return Err(s.voice.without_foreground(&mut s.host));
        }
        s.voice.prepare(&mut s.host, &token, &generation)
    });
    let (session, wait) = match prepared {
        Ok(value) => value,
        Err(view) => return view,
    };
    // Only the owned synchronization handle crosses this worker boundary.
    let result = blocking(move || wait.wait())
        .await
        .unwrap_or(Err(VoiceError::Native));
    if this.is_disposed() {
        return empty("closed");
    }
    this.with_mut(|s| {
        if !super::window_input::verified_workbench_target(None) {
            return s.voice.without_foreground(&mut s.host);
        }
        s.voice.complete(&mut s.host, session, &token, result)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unavailable_host() -> NativeHost {
        let root = std::env::temp_dir().join(format!(
            "lingxi-nsh-voice-unavailable-{}",
            std::process::id()
        ));
        super::super::platform::create_host(
            super::super::DesktopConfig::default(),
            root.join("missing-base.lx").to_string_lossy().into_owned(),
            root.join("missing-domain.lx")
                .to_string_lossy()
                .into_owned(),
            root.join("learning").to_string_lossy().into_owned(),
            root.join("config.json").to_string_lossy().into_owned(),
        )
    }

    #[test]
    fn voice_bridge_rejects_stale_requests_and_js_text_without_changing_host() {
        let mut host = unavailable_host();
        let mut bridge = VoiceBridge::default();
        let before = host.snapshot();
        let output = host.output_snapshot();
        let identity = host.ai_admission_identity();
        assert_eq!(bridge.snapshot(&mut host).stage, "idle");
        assert!(bridge.prepare(&mut host, "other-session", "0").is_err());
        assert!(
            !bridge
                .confirm(&mut host, "caller-supplied transcript")
                .error
                .is_empty()
        );
        assert!(!bridge.finish(&mut host, "other-session").error.is_empty());
        assert!(!bridge.cancel(&mut host, "other-session").error.is_empty());
        assert_eq!(host.snapshot(), before);
        assert_eq!(host.output_snapshot(), output);
        assert_eq!(host.ai_admission_identity(), identity);
        let other = VoiceBridge::default();
        assert_ne!(bridge.id, other.id);
    }

    #[test]
    fn voice_bridge_reports_unavailable_host_without_opening_microphone() {
        let mut host = unavailable_host();
        let mut bridge = VoiceBridge::default();
        // Missing engine is rejected by the host before entering SAPI.
        let view = bridge.start(&mut host);
        assert_eq!(view.stage, "failed");
        assert!(!view.error.is_empty());
        assert!(!view.recording);
        assert!(view.ticket.is_empty());
        assert!(view.final_text.is_empty());
        assert_eq!(bridge.snapshot(&mut host), view);
        assert!(host.output_snapshot().text.is_empty());
        assert_eq!(bridge.close(&mut host).stage, "cancelled");
    }
}
