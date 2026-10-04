//! Provider 的同步结构化接缝与纯 Rust 测试实现。

use crate::{AiError, ProviderKind, ProviderRequest, ProviderResult, Track};

/// Provider 明确声明可处理的调度轨道。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ProviderCapabilities {
    track_b: bool,
    track_c: bool,
}

impl ProviderCapabilities {
    #[must_use]
    pub const fn new(track_b: bool, track_c: bool) -> Self {
        Self { track_b, track_c }
    }

    #[must_use]
    pub const fn supports(self, track: Track) -> bool {
        match track {
            Track::B => self.track_b,
            Track::C => self.track_c,
        }
    }
}

/// 文本模型提供方接缝；调用由宿主同步驱动，不创建异步任务。
pub trait LanguageModelProvider {
    fn capabilities(&self) -> ProviderCapabilities;

    fn process(&mut self, request: &ProviderRequest) -> ProviderResult;
}

/// 语音识别文本提供方接缝；不接收音频或平台对象。
pub trait SpeechProvider {
    fn capabilities(&self) -> ProviderCapabilities;

    fn process(&mut self, request: &ProviderRequest) -> ProviderResult;
}

/// 只用于纯 Rust 测试和宿主接缝验证的确定性 Provider。
#[derive(Debug, Clone)]
pub struct MockProvider {
    capabilities: ProviderCapabilities,
    output: Result<String, AiError>,
}

impl MockProvider {
    #[must_use]
    pub const fn new(capabilities: ProviderCapabilities, output: Result<String, AiError>) -> Self {
        Self {
            capabilities,
            output,
        }
    }

    fn result(&self, request: &ProviderRequest, provider_kind: ProviderKind) -> ProviderResult {
        ProviderResult::new(
            request.request_id(),
            request.generation(),
            provider_kind,
            self.output.clone(),
        )
    }
}

impl LanguageModelProvider for MockProvider {
    fn capabilities(&self) -> ProviderCapabilities {
        self.capabilities
    }

    fn process(&mut self, request: &ProviderRequest) -> ProviderResult {
        self.result(request, ProviderKind::LanguageModel)
    }
}

impl SpeechProvider for MockProvider {
    fn capabilities(&self) -> ProviderCapabilities {
        self.capabilities
    }

    fn process(&mut self, request: &ProviderRequest) -> ProviderResult {
        self.result(request, ProviderKind::Speech)
    }
}
