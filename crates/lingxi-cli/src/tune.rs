//! `--tune 名=值` → `EngineConfig`。名字与取值范围由 `EngineConfig::set` 决定。
use lingxi_engine::EngineConfig;

pub fn apply(mut config: EngineConfig, tunes: &[String]) -> Result<EngineConfig, String> {
    for tune in tunes {
        let Some((name, value)) = tune.split_once('=') else {
            return Err(format!("bad --tune `{tune}`; expected name=value"));
        };
        config
            .set(name.trim(), value.trim())
            .map_err(|err| err.to_string())?;
    }
    Ok(config)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn applies_in_order_and_reports_errors() {
        let config = apply(
            EngineConfig::default(),
            &["beam_width=3".into(), " beam_width = 5 ".into()],
        )
        .unwrap();
        assert_eq!(config.beam_width, 5);
        assert!(
            apply(EngineConfig::default(), &["beam_width".into()])
                .unwrap_err()
                .contains("name=value")
        );
        assert!(
            apply(EngineConfig::default(), &["nope=1".into()])
                .unwrap_err()
                .contains("valid names")
        );
    }
}
