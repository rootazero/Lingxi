//! Runs the built `lingxi-dict` against a local HTTP server, with dictionaries the engine accepts.
use dict::Dictionary;
use lingxi_dictionaries::distribution::{sha256, ReleaseManifest};
use std::{
    fs,
    io::{BufRead, BufReader},
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::atomic::{AtomicU64, Ordering},
    thread,
    time::{Duration, Instant},
};

const REQUIRED_FILES: [&str; 6] = [
    "base.lx",
    "domain.lx",
    "english-words.tsv",
    "emoji-annotations.tsv",
    "emoji-search.tsv",
    "levels-en.tsv",
];

struct Fixture {
    root: PathBuf,
    server: Child,
    url: String,
}

struct Outcome {
    ok: bool,
    stdout: String,
    /// What the addon shows the user.
    reason: String,
}

impl Fixture {
    fn new() -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let repository = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
        let root = std::env::temp_dir().join(format!(
            "lingxi-dict-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = fs::remove_dir_all(&root);
        let release = root.join("fixture/release");
        for directory in ["fixture/release", "control/hold", "control/fail", "config"] {
            fs::create_dir_all(root.join(directory)).unwrap();
        }
        for file in
            fs::read_dir(repository.join("distribution/fixtures/synthetic-v3/release")).unwrap()
        {
            let file = file.unwrap();
            fs::copy(file.path(), release.join(file.file_name())).unwrap();
        }
        for (name, rows) in [
            ("base.lx", "你好\tni hao\t100\n"),
            ("domain.lx", "灵犀\tling xi\t100\n"),
        ] {
            Dictionary::parse_tsv(rows)
                .unwrap()
                .save(&release.join(name), 1)
                .unwrap();
        }
        for (name, text) in [
            ("english-words.tsv", "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories\nhello\thello\t-\trank-fallback\tesdb\tesdb-60\n"),
            ("emoji-annotations.tsv", "# lingxi-emoji-resource-v1 word emoji\n你好\t👋\n"),
            ("emoji-search.tsv", "# lingxi-emoji-search-resource-v1 id category zh en aliases text\n1f44b\temoji\t你好|挥手\thello|wave\t\t👋\n"),
        ] {
            fs::write(release.join(name), text).unwrap();
        }
        fs::copy(
            repository.join("core/data/levels/levels-en.tsv"),
            release.join("levels-en.tsv"),
        )
        .unwrap();
        let mut server = Command::new("python3")
            .arg(
                repository
                    .join("apple/shared/Tests/LingxiDictionaryDistributionTests/http_fixture.py"),
            )
            .args([root.join("fixture").as_os_str(), "normal".as_ref()])
            .arg(root.join("control"))
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        let mut port = String::new();
        BufReader::new(server.stdout.take().unwrap())
            .read_line(&mut port)
            .unwrap();
        let fixture = Self {
            root,
            server,
            url: format!("http://127.0.0.1:{}/channel.json", port.trim()),
        };
        fixture.publish(|_| {});
        fixture
    }

    /// Publishes the files as they are now, after `change` to the manifest.
    fn publish(&self, change: impl FnOnce(&mut ReleaseManifest)) {
        let release = self.root.join("fixture/release");
        let file = release.join("manifest.json");
        let mut manifest: ReleaseManifest =
            serde_json::from_slice(&fs::read(&file).unwrap()).unwrap();
        change(&mut manifest);
        for resource in &mut manifest.resources {
            let bytes = fs::read(release.join(&resource.filename)).unwrap();
            resource.byte_length = bytes.len() as u64;
            resource.sha256 = sha256(&bytes);
        }
        fs::write(file, serde_json::to_vec(&manifest).unwrap()).unwrap();
    }

    fn withdraw(&self, id: &str) {
        fs::write(
            self.root.join("fixture/withdrawn.json"),
            serde_json::to_vec(&[id]).unwrap(),
        )
        .unwrap();
    }

    fn command(&self, arguments: &[&str]) -> Command {
        let mut command = Command::new(env!("CARGO_BIN_EXE_lingxi-dict"));
        command
            .args(arguments)
            .env("XDG_CONFIG_HOME", self.root.join("config"))
            .env("LINGXI_DICT_TEST_CHANNEL", &self.url);
        command
    }

    fn run(&self, arguments: &[&str]) -> Outcome {
        let output = self.command(arguments).output().unwrap();
        let stderr = String::from_utf8(output.stderr).unwrap();
        let last = stderr.lines().last().unwrap_or_default();
        Outcome {
            ok: output.status.success(),
            stdout: String::from_utf8(output.stdout).unwrap(),
            reason: last.trim_start_matches("lingxi-dict: ").to_owned(),
        }
    }

    fn ok(&self, arguments: &[&str]) -> String {
        let outcome = self.run(arguments);
        assert!(outcome.ok, "{arguments:?}: {}", outcome.reason);
        outcome.stdout
    }

    /// The reason a command failed. It is shown to the user, so it never names a local path.
    fn refused(&self, arguments: &[&str]) -> String {
        let outcome = self.run(arguments);
        assert!(!outcome.ok, "{arguments:?}: {}", outcome.stdout);
        assert!(!outcome.reason.is_empty());
        assert!(!outcome.reason.contains(self.root.to_str().unwrap()));
        outcome.reason
    }

    fn dict(&self) -> PathBuf {
        self.root.join("config/lingxi/dict")
    }

    fn active(&self) -> Option<String> {
        let state = fs::read(self.dict().join("active.json")).ok()?;
        let state: serde_json::Value = serde_json::from_slice(&state).unwrap();
        state["active"].as_str().map(str::to_owned)
    }

    fn requested(&self, name: &str) -> bool {
        fs::read_to_string(self.root.join("control/requests.log"))
            .unwrap_or_default()
            .lines()
            .any(|line| line == name)
    }

    fn table(&self, release: &str, name: &str) -> PathBuf {
        self.dict()
            .join("auxiliary/official")
            .join(release)
            .join(name)
    }

    fn fail(&self, name: &str, kind: &str) {
        fs::write(self.root.join("control/fail").join(name), kind).unwrap();
    }

    fn row(&self, id: &str) -> String {
        self.ok(&["list"])
            .lines()
            .find(|line| line.starts_with(&format!("{id}\t")))
            .unwrap()
            .to_owned()
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = self.server.kill();
        let _ = self.server.wait();
        let _ = fs::remove_dir_all(&self.root);
    }
}

const FIRST: &str = "2026.12.22.3";
const SECOND: &str = "2026.12.31.1";

#[test]
fn first_update_downloads_only_the_required_files() {
    let fixture = Fixture::new();
    assert!(fixture.refused(&["list"]).contains("尚未安装"));
    // Held for a while, because progress is sampled and a local download can be over at once.
    let hold = fixture.root.join("control/hold/base.lx");
    fs::write(&hold, "").unwrap();
    let release = thread::spawn(move || {
        thread::sleep(Duration::from_millis(1500));
        fs::remove_file(hold).unwrap();
    });
    let output = fixture.ok(&["update"]);
    release.join().unwrap();
    assert!(output.contains("正在下载 "), "{output}");
    assert_eq!(fixture.active().as_deref(), Some(FIRST));
    for name in REQUIRED_FILES {
        assert!(fixture.requested(name), "{name}");
    }
    for name in ["aux-strokes.tsv", "wanxiang.tsv", "moqi.tsv"] {
        assert!(!fixture.requested(name), "{name}");
    }
    assert!(fixture.ok(&["update"]).contains("已是最新版本"));
}

#[test]
fn a_table_is_installed_kept_by_updates_and_removed_once_unused() {
    let fixture = Fixture::new();
    fixture.ok(&["update"]);
    assert!(fixture.row("moqi").contains("墨奇辅助码\t未下载"));
    assert!(fixture.refused(&["install", "none"]).contains("none"));
    // A table placed by hand, which no command may touch.
    let own = fixture
        .dict()
        .join("auxiliary/imported/tables/moqi/table.tsv");
    fs::create_dir_all(own.parent().unwrap()).unwrap();
    fs::write(&own, "own").unwrap();

    fixture.ok(&["install", "moqi"]);
    assert!(fixture.row("moqi").contains("已下载"));
    assert!(fixture.table(FIRST, "moqi.tsv").is_file());
    assert!(!fixture.requested("wanxiang.tsv"));

    fixture.publish(|manifest| manifest.release_id = SECOND.into());
    assert!(fixture.ok(&["update"]).contains(SECOND));
    assert_eq!(fixture.active().as_deref(), Some(SECOND));
    assert!(fixture.table(SECOND, "moqi.tsv").is_file());

    let settings = fixture.root.join("config/fcitx5/conf");
    fs::create_dir_all(&settings).unwrap();
    let settings = settings.join("lingxi.conf");
    fs::write(&settings, "AuxiliaryTable=released-auxiliary-moqi\n").unwrap();
    assert!(fixture.refused(&["remove", "moqi"]).contains("正在使用"));
    assert!(fixture.table(SECOND, "moqi.tsv").is_file());
    fs::write(&settings, "AuxiliaryTable=moqi\n").unwrap();
    fixture.ok(&["remove", "moqi"]);
    assert!(!fixture.table(SECOND, "moqi.tsv").exists());
    assert!(fixture.ok(&["remove", "moqi"]).contains("没有下载"));
    assert_eq!(fs::read_to_string(own).unwrap(), "own");
}

#[test]
fn an_update_that_drops_a_downloaded_table_needs_confirmation() {
    let fixture = Fixture::new();
    fixture.ok(&["update"]);
    fixture.ok(&["install", "moqi"]);
    fixture.publish(|manifest| {
        manifest.release_id = SECOND.into();
        manifest.resources.retain(|r| !r.id.starts_with("moqi"));
    });
    let reason = fixture.refused(&["update"]);
    assert!(
        reason.contains("moqi") && reason.contains("--drop-missing"),
        "{reason}"
    );
    assert_eq!(fixture.active().as_deref(), Some(FIRST));
    fixture.ok(&["update", "--drop-missing"]);
    assert_eq!(fixture.active().as_deref(), Some(SECOND));
}

#[test]
fn a_withdrawn_release_is_replaced_by_the_one_the_channel_returns_to() {
    let fixture = Fixture::new();
    fixture.ok(&["update"]);
    fixture.ok(&["install", "moqi"]);
    fixture.publish(|manifest| manifest.release_id = SECOND.into());
    fixture.ok(&["update"]);
    assert_eq!(fixture.active().as_deref(), Some(SECOND));

    fixture.withdraw(SECOND);
    fixture.publish(|manifest| manifest.release_id = FIRST.into());
    assert!(fixture.ok(&["update"]).contains(FIRST));
    assert_eq!(fixture.active().as_deref(), Some(FIRST));
    assert!(fixture.row("moqi").contains("已下载"));
    assert!(fixture.ok(&["update"]).contains("已是最新版本"));

    // The corrected version is a new release.
    fixture.publish(|manifest| manifest.release_id = "2026.12.31.2".into());
    fixture.ok(&["update"]);
    assert_eq!(fixture.active().as_deref(), Some("2026.12.31.2"));
}

#[test]
fn withdrawing_the_only_release_keeps_it_working_and_does_not_blame_the_program() {
    let fixture = Fixture::new();
    fixture.ok(&["update"]);
    fixture.withdraw(FIRST);
    let reason = fixture.refused(&["update"]);
    assert!(reason.contains("撤回"), "{reason}");
    assert_eq!(fixture.active().as_deref(), Some(FIRST));
    assert!(fixture.row("moqi").contains("未下载"));

    let fresh = Fixture::new();
    fresh.withdraw(FIRST);
    let reason = fresh.refused(&["update"]);
    assert!(reason.contains("暂时没有可用"), "{reason}");
    assert_eq!(fresh.active(), None);
}

#[test]
fn failed_downloads_leave_the_installed_release_alone() {
    let mut fixture = Fixture::new();
    fixture.fail("base.lx", "corrupt");
    fixture.refused(&["update"]);
    assert_eq!(fixture.active(), None);
    fs::remove_file(fixture.root.join("control/fail/base.lx")).unwrap();
    fixture.ok(&["update"]);

    fixture.publish(|manifest| manifest.release_id = SECOND.into());
    for kind in ["corrupt", "interrupt"] {
        fixture.fail("domain.lx", kind);
        fixture.refused(&["update"]);
        assert_eq!(fixture.active().as_deref(), Some(FIRST), "{kind}");
    }
    fixture.fail("moqi.tsv", "interrupt");
    fixture.refused(&["install", "moqi"]);
    fixture.server.kill().unwrap();
    fixture.server.wait().unwrap();
    assert!(fixture.refused(&["update"]).contains("网络连接失败"));
    assert_eq!(fixture.active().as_deref(), Some(FIRST));
    // Listing needs no network.
    assert!(fixture.row("moqi").contains("未下载"));
}

#[test]
fn a_second_command_is_refused_and_a_killed_one_leaves_nothing_behind() {
    let fixture = Fixture::new();
    let hold = fixture.root.join("control/hold/base.lx");
    fs::write(&hold, "").unwrap();
    let mut first = fixture
        .command(&["update"])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let deadline = Instant::now() + Duration::from_secs(20);
    while !fixture.requested("base.lx") {
        assert!(Instant::now() < deadline);
        thread::sleep(Duration::from_millis(10));
    }
    assert!(fixture.refused(&["update"]).contains("正在运行"));
    first.kill().unwrap();
    first.wait().unwrap();
    fs::remove_file(hold).unwrap();
    assert_eq!(fixture.active(), None);
    fixture.ok(&["update"]);
    let left: Vec<_> = fs::read_dir(fixture.dict().join("staging"))
        .into_iter()
        .flatten()
        .flatten()
        .map(|entry| entry.path())
        .collect();
    assert!(left.is_empty(), "{left:?}");
}

#[test]
fn an_unattended_update_leaves_metered_networks_alone() {
    use std::os::unix::fs::PermissionsExt;
    let fixture = Fixture::new();
    let bin = fixture.root.join("bin");
    fs::create_dir_all(&bin).unwrap();
    let busctl = bin.join("busctl");
    let answer = |value: &str| {
        fs::write(&busctl, format!("#!/bin/sh\necho 'u {value}'\n")).unwrap();
        fs::set_permissions(&busctl, fs::Permissions::from_mode(0o755)).unwrap();
        fixture
            .command(&["update", "--if-unmetered"])
            .env("PATH", format!("{}:/usr/bin:/bin", bin.display()))
            .output()
            .unwrap()
    };
    for metered in ["1", "3"] {
        let output = answer(metered);
        assert!(!output.status.success());
        assert!(String::from_utf8(output.stderr)
            .unwrap()
            .contains("按流量计费"));
        assert!(!fixture.requested("channel.json"));
    }
    assert!(answer("4").status.success());
    assert_eq!(fixture.active().as_deref(), Some(FIRST));
}
