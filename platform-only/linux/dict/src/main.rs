//! `lingxi-dict`: downloads and manages the official dictionaries for the fcitx5 addon, which
//! never uses the network itself. The last line on stderr says why a command failed.
use lingxi_dictionaries::{
    updates::{DictionaryUpdater, OptionalPhase, OptionalResourceState, UpdateSnapshot},
    validation::validate_dictionary_release,
};
use std::{
    collections::BTreeSet,
    env, fs,
    path::{Path, PathBuf},
    process::{Command, ExitCode, Stdio},
    thread,
    time::Duration,
};

const USAGE: &str = "用法：
  lingxi-dict update [--drop-missing]  下载或更新词库；新版本不再提供已下载的可选词库时，须加 --drop-missing 确认
  lingxi-dict list                     列出可选词库和辅助码表
  lingxi-dict install <id>             下载一个可选词库或辅助码表
  lingxi-dict remove <id>              删除一个可选词库或辅助码表";
/// How the addon's settings name an official table, so that it cannot be taken for an own one.
const RELEASED_TABLE_PREFIX: &str = "released-auxiliary-";
/// What the addon selects until the user chooses (`DefaultTable` in `auxiliary.h`).
const DEFAULT_TABLE: &str = "builtin-strokes";

type Result<T> = std::result::Result<T, String>;

fn main() -> ExitCode {
    let arguments: Vec<String> = env::args().skip(1).collect();
    let arguments: Vec<&str> = arguments.iter().map(String::as_str).collect();
    let result = match arguments[..] {
        ["update"] => update(false),
        ["update", "--drop-missing"] => update(true),
        ["update", "--if-unmetered"] => unattended_update(),
        ["list"] => list(),
        ["install", id] => install(id),
        ["remove", id] => remove(id),
        ["help" | "--help" | "-h"] => {
            println!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        _ => {
            eprintln!("{USAGE}");
            return ExitCode::from(2);
        }
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("lingxi-dict: {message}");
            ExitCode::FAILURE
        }
    }
}

/// The same directory the addon uses (`paths.h`).
fn config_home() -> Result<PathBuf> {
    let absolute = |name| {
        env::var_os(name)
            .map(PathBuf::from)
            .filter(|path| path.is_absolute())
    };
    absolute("XDG_CONFIG_HOME")
        .or_else(|| absolute("HOME").map(|home| home.join(".config")))
        .ok_or_else(|| "无法确定配置目录（HOME 未设置）".into())
}

#[cfg(not(feature = "test-channel"))]
fn channel() -> Option<String> {
    option_env!("LINGXI_DICTIONARY_CHANNEL_URL")
        .filter(|url| url.starts_with("https://"))
        .map(str::to_owned)
}

#[cfg(feature = "test-channel")]
fn channel() -> Option<String> {
    env::var("LINGXI_DICT_TEST_CHANNEL")
        .ok()
        .filter(|url| url.starts_with("http://127.0.0.1:"))
}

struct Session {
    updater: DictionaryUpdater,
    // Declared last: released only after the updater has stopped writing.
    _lock: fs::File,
}

impl Session {
    fn open() -> Result<Self> {
        let root = config_home()?.join("lingxi/dict");
        let failed = |error: std::io::Error| {
            eprintln!("{}: {error}", root.display());
            "无法写入词库目录，请检查权限和磁盘空间".to_owned()
        };
        fs::create_dir_all(&root).map_err(failed)?;
        let lock = fs::File::create(root.join(".lingxi-dict.lock")).map_err(failed)?;
        match lock.try_lock() {
            Ok(()) => {}
            Err(fs::TryLockError::WouldBlock) => {
                return Err("另一个 lingxi-dict 正在运行，请稍后再试".into())
            }
            Err(fs::TryLockError::Error(error)) => return Err(failed(error)),
        }
        // Left behind by a run that was killed; the lock says nobody is using them.
        remove_stale_downloads(&root.join("staging"));
        let updater = DictionaryUpdater::open(root, channel(), validate_dictionary_release)?;
        Ok(Self {
            updater,
            _lock: lock,
        })
    }

    /// Waits until `done` accepts the state, printing the download progress on the way.
    fn wait(&self, done: impl Fn(&UpdateSnapshot) -> bool) -> UpdateSnapshot {
        let mut shown = None;
        loop {
            let view = self.updater.snapshot();
            if done(&view) {
                return view;
            }
            let progress = if view.phase == "downloading" {
                Some((view.downloaded_bytes, view.total_bytes))
            } else {
                view.optional_resources
                    .iter()
                    .find(|item| item.phase == OptionalPhase::Downloading)
                    .map(|item| (item.downloaded_bytes, item.byte_length))
            };
            let percent = progress.map(|(got, total)| got * 100 / total.max(1));
            if percent.is_some() && percent != shown {
                shown = percent;
                println!("正在下载 {}%", percent.unwrap_or_default());
            }
            thread::sleep(Duration::from_millis(50));
        }
    }

    fn settled(&self) -> UpdateSnapshot {
        self.wait(|view| !matches!(view.phase.as_str(), "checking" | "downloading"))
    }

    fn optional(&self) -> Result<Vec<OptionalResourceState>> {
        let view = self.wait(|view| !view.resources_pending);
        if view.active_release_id.is_none() {
            return Err("词库尚未安装，请先运行 lingxi-dict update".into());
        }
        Ok(view.optional_resources)
    }

    fn find(&self, id: &str) -> Result<OptionalResourceState> {
        self.optional()?
            .into_iter()
            .find(|item| item.id == id)
            .ok_or_else(|| format!("没有名为 {id} 的可选词库，可用 lingxi-dict list 查看"))
    }
}

fn remove_stale_downloads(staging: &Path) {
    for entry in fs::read_dir(staging).into_iter().flatten().flatten() {
        if entry.file_name().to_string_lossy().starts_with("download-") {
            let _ = fs::remove_dir_all(entry.path());
        }
    }
}

fn update(drop_missing: bool) -> Result<()> {
    let session = Session::open()?;
    session.updater.check(true);
    let mut view = session.settled();
    if view.phase == "available" {
        let dropped = &view.dropped_resource_ids;
        if !dropped.is_empty() && !drop_missing {
            return Err(format!(
                "新版本不再提供：{}。确认更新请运行 lingxi-dict update --drop-missing",
                dropped.join("、")
            ));
        }
        session.updater.install(&dropped.iter().cloned().collect());
        view = session.settled();
    }
    match view.phase.as_str() {
        "current" => {
            let id = view.active_release_id.unwrap_or_default();
            println!("词库已是最新版本 {id}");
            Ok(())
        }
        "readyToActivate" => {
            let release = session.updater.activate_prepared().map_err(|error| {
                eprintln!("{error}");
                "词库已下载，但无法启用，请重试".to_owned()
            })?;
            let release = release.ok_or("词库已下载，但无法启用，请重试")?;
            println!("词库已更新到 {}", release.manifest.release_id);
            Ok(())
        }
        _ => Err(view
            .message
            .unwrap_or_else(|| "词库更新失败，请重试".into())),
    }
}

/// How the addon starts the first download, which nobody confirmed.
fn unattended_update() -> Result<()> {
    if metered() {
        return Err("当前网络按流量计费，未自动下载".into());
    }
    update(false)
}

/// NetworkManager says 1 (yes) or 3 (guessed yes). Without it nothing is known.
fn metered() -> bool {
    Command::new("busctl")
        .args(["--system", "--timeout=5", "get-property"])
        .args([
            "org.freedesktop.NetworkManager",
            "/org/freedesktop/NetworkManager",
            "org.freedesktop.NetworkManager",
            "Metered",
        ])
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .is_ok_and(|output| matches!(output.stdout.trim_ascii(), b"u 1" | b"u 3"))
}

fn list() -> Result<()> {
    for item in Session::open()?.optional()? {
        let state = match item.phase {
            OptionalPhase::Installed => "已下载",
            OptionalPhase::Failed => "已损坏",
            _ => "未下载",
        };
        let note = item.unavailable_reason.or(item.message).unwrap_or_default();
        println!(
            "{}\t{}\t{state}\t{} 字节\t{note}",
            item.id, item.name, item.byte_length
        );
    }
    Ok(())
}

fn install(id: &str) -> Result<()> {
    let session = Session::open()?;
    session.find(id)?;
    session.updater.download_optional(id);
    session.wait(|view| {
        view.optional_resources.iter().all(|item| {
            !matches!(
                item.phase,
                OptionalPhase::Queued | OptionalPhase::Downloading
            )
        })
    });
    let item = session.find(id)?;
    if item.phase != OptionalPhase::Installed {
        return Err(item.message.unwrap_or_else(|| "下载失败，请重试".into()));
    }
    println!("已下载 {}", item.name);
    Ok(())
}

fn remove(id: &str) -> Result<()> {
    let session = Session::open()?;
    let item = session.find(id)?;
    if !item.removable {
        println!("{} 没有下载", item.name);
        return Ok(());
    }
    let settings = fs::read_to_string(config_home()?.join("fcitx5/conf/lingxi.conf"));
    let active: BTreeSet<String> = selected_table(&settings.unwrap_or_default())
        .into_iter()
        .collect();
    session.updater.remove_optional(id, &active);
    let after = session.find(id)?;
    if after.removable {
        return Err(after.message.unwrap_or_else(|| "删除失败，请重试".into()));
    }
    println!("已删除 {}", item.name);
    Ok(())
}

/// The official table selected in the addon's settings. An explicit choice counts as used even
/// while auxiliary codes are switched off, because switching them on again needs it; the default
/// one only counts while they are on.
fn selected_table(settings: &str) -> Option<String> {
    let value = |name: &str| {
        settings
            .lines()
            .take_while(|line| !line.starts_with('['))
            .find_map(|line| line.strip_prefix(name)?.strip_prefix('='))
            .map(|value| value.trim().trim_matches('"'))
    };
    match value("AuxiliaryTable") {
        Some(table) => table.strip_prefix(RELEASED_TABLE_PREFIX).map(str::to_owned),
        None => (value("AuxiliaryEnabled") == Some("True")).then(|| DEFAULT_TABLE.to_owned()),
    }
}

#[cfg(test)]
mod tests {
    use super::selected_table;

    #[test]
    fn only_an_official_table_of_the_top_section_is_selected() {
        let selected = |text| selected_table(text);
        assert_eq!(
            selected("# x\nAuxiliaryTable=released-auxiliary-moqi\n\n[VoiceKey]\n0=a\n"),
            Some("moqi".into())
        );
        assert_eq!(
            selected("AuxiliaryTable=\"released-auxiliary-moqi\"\n"),
            Some("moqi".into())
        );
        assert_eq!(selected("AuxiliaryTable=moqi\n"), None);
        assert_eq!(selected("AuxiliaryTable=\n"), None);
        assert_eq!(selected("AuxiliaryEnabled=True\nAuxiliaryTable=\n"), None);
        assert_eq!(selected("AuxiliaryEnabled=False\n"), None);
        assert_eq!(
            selected("AuxiliaryEnabled=True\n"),
            Some("builtin-strokes".into())
        );
        assert_eq!(
            selected("[A]\nAuxiliaryTable=released-auxiliary-moqi\n"),
            None
        );
    }
}
