//! Provider 的同步结构化接缝与纯 Rust 测试实现。

use crate::{
    ProviderOutput, ProviderRequest, ProviderResult, ProviderStatus, ProviderUsage, Track,
};

/// Provider 可执行的结构化操作种类（能力协商用）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OperationKind {
    Text,
    CandidateRanking,
    Correction,
}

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

    /// 操作级能力协商；不影响现有 `supports(Track)` 轨道路由。
    ///
    /// 文本操作要求至少一个轨道可用；候选重排目前对齐 Track B。
    #[must_use]
    pub const fn supports_operation(self, operation: OperationKind) -> bool {
        match operation {
            OperationKind::Text => self.track_b || self.track_c,
            OperationKind::CandidateRanking => self.track_b,
            OperationKind::Correction => self.track_b,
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
    output: ProviderOutput,
}

impl MockProvider {
    #[must_use]
    pub const fn new(capabilities: ProviderCapabilities, output: ProviderOutput) -> Self {
        Self {
            capabilities,
            output,
        }
    }

    fn result(&self, request: &ProviderRequest) -> ProviderResult {
        let input_units = match request.operation() {
            crate::ProviderOperation::Translation(request) => {
                u32::try_from(request.input.source.len()).unwrap_or(u32::MAX)
            }
            crate::ProviderOperation::Text { input, .. } => {
                u32::try_from(input.len()).unwrap_or(u32::MAX)
            }
            crate::ProviderOperation::CandidateRanking(input) => input
                .snapshot()
                .candidates()
                .iter()
                .map(|candidate| candidate.text().len())
                .try_fold(0_u32, |total, bytes| {
                    total.checked_add(u32::try_from(bytes).unwrap_or(u32::MAX))
                })
                .unwrap_or(u32::MAX),
            crate::ProviderOperation::Correction(input) => {
                u32::try_from(input.text().len()).unwrap_or(u32::MAX)
            }
        };
        ProviderResult::new(
            request.request_id(),
            request.generation(),
            request.track(),
            ProviderStatus::Succeeded,
            Some(self.output.clone()),
            ProviderUsage {
                input_units,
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
