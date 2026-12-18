//! Locates a streaming zipformer transducer (sherpa-onnx layout). Models are never bundled;
//! each lives in its own directory under the user's data dir.

use std::path::{Path, PathBuf};

/// Preferred model directories, best first; see README for the measurements behind the order.
pub const PREFERRED: &[&str] = &[
    "sherpa-onnx-x-asr-960ms-streaming-zipformer-transducer-zh-en-punct-int8-2026-06-05",
    "sherpa-onnx-x-asr-480ms-streaming-zipformer-transducer-zh-en-punct-int8-2026-06-05",
];

/// Files of one transducer model.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Model {
    pub dir: PathBuf,
    pub encoder: PathBuf,
    pub decoder: PathBuf,
    pub joiner: PathBuf,
    pub tokens: PathBuf,
}

impl Model {
    /// Reads a model directory; int8 weights win over full precision when both exist.
    pub fn open(dir: &Path) -> Option<Self> {
        let names: Vec<String> = std::fs::read_dir(dir)
            .ok()?
            .filter_map(|e| e.ok()?.file_name().into_string().ok())
            .collect();
        let pick = |prefix: &str| {
            names
                .iter()
                .filter(|n| n.starts_with(prefix) && n.ends_with(".onnx"))
                .min_by_key(|n| (!n.contains(".int8."), n.as_str()))
                .map(|n| dir.join(n))
        };
        let tokens = dir.join("tokens.txt");
        Some(Self {
            encoder: pick("encoder")?,
            decoder: pick("decoder")?,
            joiner: pick("joiner")?,
            tokens: tokens.is_file().then_some(tokens)?,
            dir: dir.to_owned(),
        })
    }

    pub fn name(&self) -> String {
        self.dir
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default()
    }
}

/// `$XDG_DATA_HOME/Lingxi/voice/models`, defaulting to `~/.local/share/Lingxi/voice/models`.
pub fn models_dir(env: impl Fn(&str) -> Option<String>) -> Option<PathBuf> {
    let data = env("XDG_DATA_HOME")
        .filter(|v| Path::new(v).is_absolute())
        .map(PathBuf::from)
        .or_else(|| {
            env("HOME")
                .filter(|v| !v.is_empty())
                .map(|home| Path::new(&home).join(".local/share"))
        })?;
    Some(data.join("Lingxi/voice/models"))
}

/// An explicit directory must hold a model; otherwise the preferred list, then any other
/// model directory in name order. `Err` carries the path that was searched.
pub fn locate(explicit: Option<&Path>, dir: Option<&Path>) -> Result<Model, PathBuf> {
    if let Some(path) = explicit {
        return Model::open(path).ok_or_else(|| path.to_owned());
    }
    let dir = dir.ok_or_else(PathBuf::new)?;
    if let Some(found) = PREFERRED
        .iter()
        .find_map(|name| Model::open(&dir.join(name)))
    {
        return Ok(found);
    }
    let mut others: Vec<PathBuf> = std::fs::read_dir(dir)
        .map_err(|_| dir.to_owned())?
        .filter_map(|entry| entry.ok().map(|e| e.path()))
        .filter(|p| p.is_dir())
        .collect();
    others.sort();
    others
        .iter()
        .find_map(|p| Model::open(p))
        .ok_or_else(|| dir.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let dir =
            std::env::temp_dir().join(format!("lingxi-voice-model-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap_or_else(|e| panic!("{e}"));
        dir
    }

    fn model(dir: &Path, files: &[&str]) {
        std::fs::create_dir_all(dir).unwrap_or_else(|e| panic!("{e}"));
        for name in files {
            std::fs::write(dir.join(name), b"x").unwrap_or_else(|e| panic!("{e}"));
        }
    }

    const FULL: &[&str] = &[
        "encoder.onnx",
        "encoder.int8.onnx",
        "decoder.onnx",
        "joiner.int8.onnx",
        "tokens.txt",
    ];

    #[test]
    fn data_dir_follows_xdg_rules() {
        let env = |key: &str| match key {
            "XDG_DATA_HOME" => Some("relative/ignored".into()),
            "HOME" => Some("/home/u".into()),
            _ => None,
        };
        assert_eq!(
            models_dir(env),
            Some(PathBuf::from("/home/u/.local/share/Lingxi/voice/models"))
        );
        let xdg = |key: &str| (key == "XDG_DATA_HOME").then(|| "/data".to_owned());
        assert_eq!(
            models_dir(xdg),
            Some(PathBuf::from("/data/Lingxi/voice/models"))
        );
        assert_eq!(models_dir(|_| None), None);
    }

    #[test]
    fn model_dir_prefers_int8_and_requires_every_part() {
        let dir = scratch("open");
        model(&dir, FULL);
        let m = Model::open(&dir).unwrap_or_else(|| panic!("complete model"));
        assert_eq!(m.encoder, dir.join("encoder.int8.onnx"));
        assert_eq!(m.decoder, dir.join("decoder.onnx"));
        std::fs::remove_file(dir.join("joiner.int8.onnx")).unwrap_or_else(|e| panic!("{e}"));
        assert_eq!(
            Model::open(&dir),
            None,
            "paraformer/CTC layouts are not transducers"
        );
    }

    #[test]
    fn preferred_model_wins_then_any_complete_dir() {
        let root = scratch("prefer");
        assert!(locate(None, Some(&root)).is_err());
        model(&root.join("broken"), &["encoder.onnx", "tokens.txt"]);
        assert!(locate(None, Some(&root)).is_err());
        model(&root.join("other"), FULL);
        assert_eq!(
            locate(None, Some(&root)).map(|m| m.name()).as_deref(),
            Ok("other")
        );
        model(&root.join(PREFERRED[1]), FULL);
        model(&root.join(PREFERRED[0]), FULL);
        assert_eq!(
            locate(None, Some(&root)).map(|m| m.name()),
            Ok(PREFERRED[0].to_owned())
        );
    }

    #[test]
    fn explicit_model_must_be_complete() {
        let root = scratch("explicit");
        let missing = root.join("nope");
        assert_eq!(locate(Some(&missing), Some(&root)), Err(missing));
        model(&root.join("mine"), FULL);
        assert_eq!(
            locate(Some(&root.join("mine")), None)
                .map(|m| m.name())
                .as_deref(),
            Ok("mine")
        );
        assert_eq!(locate(None, None), Err(PathBuf::new()));
    }
}
