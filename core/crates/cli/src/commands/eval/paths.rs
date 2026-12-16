//! 报告路径在任何评测或教学副作用前校验，含符号链接别名和学习目录。
use super::Options;
use std::path::{Path, PathBuf};

fn resolved(path: &Path) -> Result<PathBuf, Box<dyn std::error::Error>> {
    if path.exists() {
        return Ok(std::fs::canonicalize(path)?);
    }
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let name = path.file_name().ok_or("report path needs a filename")?;
    Ok(resolved(parent)?.join(name))
}

pub(super) fn validate(options: &Options) -> Result<(), Box<dyn std::error::Error>> {
    let mut inputs = vec![options.dict.as_path(), options.set.as_path()];
    inputs.extend(options.domain.as_deref());
    inputs.extend(options.extensions.iter().map(PathBuf::as_path));
    inputs.extend(options.readings.as_deref());
    inputs.extend(options.aux_table.as_deref());
    inputs.extend(options.learner_config.as_deref());
    let inputs = inputs
        .into_iter()
        .map(resolved)
        .collect::<Result<Vec<_>, _>>()?;
    let learning = [options.learn.as_deref(), options.learner.as_deref()]
        .into_iter()
        .flatten()
        .map(resolved)
        .collect::<Result<Vec<_>, _>>()?;
    let mut seen = Vec::new();
    for path in [options.report.as_deref(), options.report_json.as_deref()]
        .into_iter()
        .flatten()
    {
        let absolute = resolved(path)?;
        if path.is_dir()
            || inputs.contains(&absolute)
            || seen.contains(&absolute)
            || learning.iter().any(|dir| absolute.starts_with(dir))
        {
            return Err(format!(
                "report path conflicts with input/output/learning directory: {}",
                path.display()
            )
            .into());
        }
        seen.push(absolute);
    }
    Ok(())
}
