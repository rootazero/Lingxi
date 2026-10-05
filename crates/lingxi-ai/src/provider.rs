//! Provider 的同步结构化接缝与纯 Rust 测试实现。

use crate::{ProviderRequest, ProviderResult, ProviderStatus, ProviderUsage, Track};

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

/// 只用于纯 Rust 测试和宿主接缝验证的确定性 Provider。
#[derive(Debug, Clone)]
pub struct MockProvider {
    capabilities: ProviderCapabilities,
    status: ProviderStatus,
}

impl MockProvider {
    #[must_use]
    pub const fn new(capabilities: ProviderCapabilities, status: ProviderStatus) -> Self {
        Self {
            capabilities,
            status,
        }
    }

    fn result(&self, request: &ProviderRequest) -> ProviderResult {
        ProviderResult::new(
            request.request_id(),
            request.generation(),
            request.track(),
            self.status.clone(),
            ProviderUsage {
                input_units: u32::try_from(request.input().len()).unwrap_or(u32::MAX),
                output_units: 0,
            },
        )
    }
}

impl LanguageModelProvider for MockProvider {
    fn capabilities(&self) -> ProviderCapabilities {
        self.capabilities
    }

    fn process(&mut self, request: &ProviderRequest) -> ProviderResult {
        self.result(request)
    }
}
