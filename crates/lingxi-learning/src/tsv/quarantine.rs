//! 同目录隔离，只在确认名称空闲时改名。目录须单实例独占：检查与 rename 之间不提供跨进程锁。
use std::io::{self, ErrorKind};
use std::path::Path;

pub(crate) fn quarantine(dir: &Path, name: &str) -> io::Result<()> {
    quarantine_with(dir, name, &mut |p| p.try_exists(), &mut |from, to| {
        std::fs::rename(from, to)
    })
}

fn quarantine_with(
    dir: &Path,
    name: &str,
    exists: &mut dyn FnMut(&Path) -> io::Result<bool>,
    rename: &mut dyn FnMut(&Path, &Path) -> io::Result<()>,
) -> io::Result<()> {
    for n in 0..=u32::MAX {
        let suffix = if n == 0 {
            format!("{name}.corrupt")
        } else {
            format!("{name}.corrupt.{n}")
        };
        let target = dir.join(suffix);
        if !exists(&target)? {
            return rename(&dir.join(name), &target);
        }
    }
    Err(io::Error::new(
        ErrorKind::AlreadyExists,
        "no free quarantine name",
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{self, ErrorKind};

    #[test]
    fn quarantine_preserves_existing_backups() {
        let d = tempfile::tempdir().unwrap();
        for (name, body) in [
            ("words.tsv", "new"),
            ("words.tsv.corrupt", "old"),
            ("words.tsv.corrupt.1", "older"),
        ] {
            std::fs::write(d.path().join(name), body).unwrap();
        }
        quarantine(d.path(), "words.tsv").unwrap();
        for (name, body) in [
            ("words.tsv.corrupt.2", "new"),
            ("words.tsv.corrupt", "old"),
            ("words.tsv.corrupt.1", "older"),
        ] {
            assert_eq!(std::fs::read_to_string(d.path().join(name)).unwrap(), body);
        }
        assert!(!d.path().join("words.tsv").exists());
    }

    #[test]
    fn quarantine_probe_error_preserves_every_file() {
        let d = tempfile::tempdir().unwrap();
        std::fs::write(d.path().join("words.tsv"), "source").unwrap();
        std::fs::write(d.path().join("words.tsv.corrupt"), "backup").unwrap();
        let err = quarantine_with(
            d.path(),
            "words.tsv",
            &mut |p| {
                if p.ends_with("words.tsv.corrupt") {
                    Ok(true)
                } else {
                    Err(io::Error::from(ErrorKind::PermissionDenied))
                }
            },
            &mut |_, _| panic!("must not rename without a verified free name"),
        )
        .unwrap_err();
        assert_eq!(err.kind(), ErrorKind::PermissionDenied);
        assert_eq!(
            std::fs::read_to_string(d.path().join("words.tsv")).unwrap(),
            "source"
        );
        assert_eq!(
            std::fs::read_to_string(d.path().join("words.tsv.corrupt")).unwrap(),
            "backup"
        );
        assert_eq!(std::fs::read_dir(d.path()).unwrap().count(), 2);
    }

    #[test]
    fn quarantine_rename_failure_is_reported() {
        let d = tempfile::tempdir().unwrap();
        std::fs::write(d.path().join("words.tsv"), "source").unwrap();
        let err = quarantine_with(
            d.path(),
            "words.tsv",
            &mut |p| p.try_exists(),
            &mut |_, _| Err(io::Error::from(ErrorKind::Other)),
        )
        .unwrap_err();
        assert_eq!(err.kind(), ErrorKind::Other);
        assert_eq!(
            std::fs::read(d.path().join("words.tsv")).unwrap(),
            b"source"
        );
    }
}
