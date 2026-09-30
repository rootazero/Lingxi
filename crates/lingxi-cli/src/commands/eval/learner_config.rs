//! 评测专用共享 K/μ 注入，其他生产学习配置保持默认。
use lingxi_learning::LearnerConfig;
use serde::Deserialize;
use std::path::Path;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Input {
    schema_version: u32,
    #[serde(default = "default_k")]
    personal_k: f32,
    #[serde(default = "default_mu")]
    personal_mu_cap: f32,
}

fn default_k() -> f32 {
    LearnerConfig::default().personal_k
}
fn default_mu() -> f32 {
    LearnerConfig::default().personal_mu_cap
}

pub(super) fn load(path: Option<&Path>) -> Result<LearnerConfig, Box<dyn std::error::Error>> {
    let Some(path) = path else {
        return Ok(LearnerConfig::default());
    };
    let src = std::fs::read_to_string(path)?;
    let input: Input = serde_json::from_str(&src)?;
    if input.schema_version != 1
        || !input.personal_k.is_finite()
        || input.personal_k <= 0.0
        || !input.personal_mu_cap.is_finite()
        || !(0.0..=1.0).contains(&input.personal_mu_cap)
    {
        return Err(format!(
            "{}: learner config requires schema 1, finite K >0 and mu in 0..=1",
            path.display()
        )
        .into());
    }
    Ok(LearnerConfig {
        personal_k: input.personal_k,
        personal_mu_cap: input.personal_mu_cap,
        ..LearnerConfig::default()
    })
}
