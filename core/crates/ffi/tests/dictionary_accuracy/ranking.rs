//! Compare the unpaged engine result with every ABI window. Keep text out of logs.
use super::*;
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent, TextRef};
use ffi::abi::{LX_CAND_FLAG_ENGLISH, LX_CAND_KIND_EMOJI, LX_SCHEME_WUBI86};
use std::collections::HashSet;
use std::hash::{DefaultHasher, Hash, Hasher};

const SCHEMES: [&str; 8] = [
    "quanpin",
    "xiaohe",
    "ziranma",
    "microsoft",
    "sogou",
    "abc",
    "jiajia",
    "ziguang",
];

pub(super) fn replay(root: &Path) {
    for domain in [false, true] {
        let mut archive = Archive {
            root,
            domain,
            scheme: 0,
        };
        let mut digest = DefaultHasher::new();
        boundaries(&archive, &mut digest);
        for (scheme, name) in SCHEMES.iter().enumerate() {
            archive.scheme = scheme;
            compare(&archive, name, digest.clone());
        }
    }
}

fn compare(archive: &Archive, name: &str, mut digest: DefaultHasher) {
    let keys = archive.keys(PHRASE);
    let host = archive.open(None);
    let cold = host.all_pages(first_page(&host, &keys));
    let total = check_engine(archive, name, &keys, &cold, &mut digest);
    let choice = position(&cold, "倒是我通知你").expect("missing alternate full reading");
    assert_eq!(position(&cold, "到时我通知你"), Some(0));
    assert!(choice > 0);
    repeat(&host, &keys, &cold, &[0, choice]);
    record(&cold, &mut digest);
    let windows = cold
        .iter()
        .map(|p| format!("{}:{}", p.start, p.candidates.len()))
        .collect::<Vec<_>>()
        .join(",");
    println!(
        "RANK {} {} 100 {total} {windows} {:016x}",
        u8::from(archive.domain),
        archive.scheme,
        digest.finish()
    );
}

fn check_engine(
    archive: &Archive,
    name: &str,
    keys: &[u8],
    pages: &[ReplayPage],
    digest: &mut DefaultHasher,
) -> usize {
    let domain = archive.root.join("domain.lx");
    let base = Base::open_with_domain(
        &archive.root.join("base.lx"),
        archive.domain.then_some(&domain),
    )
    .unwrap();
    let mut config = EngineConfig::new(InputScheme::by_name(name).unwrap());
    config.max_candidates = ffi::abi::LX_MAX_CANDIDATES_LIMIT as usize;
    let mut engine = Engine::new(base, config);
    let mut samples = Vec::new();
    for round in 0..110 {
        engine.reset();
        for &key in keys {
            let start = Instant::now();
            std::hint::black_box(engine.handle(KeyEvent::Char(key)));
            if round >= 10 {
                samples.push(start.elapsed().as_nanos());
            }
        }
    }
    samples.sort_unstable();
    println!(
        "ENGINE {name} domain={} n={} p99_ns={}",
        archive.domain,
        samples.len(),
        samples[(samples.len() * 99).div_ceil(100) - 1]
    );
    let all = engine.candidates(0, usize::MAX);
    let flat = pages.iter().flat_map(|p| &p.candidates);
    assert_eq!(all.len(), flat.clone().count());
    for (candidate, item) in all.iter().zip(flat) {
        assert!(engine.resolve(&candidate.text) == item.text);
        assert_eq!(u32::from(candidate.key_span), item.key_span);
        if let TextRef::Static { word_id } = candidate.text {
            word_id.hash(digest);
        }
    }
    all.len()
}

fn repeat(host: &HostHandle, keys: &[u8], cold: &[ReplayPage], choices: &[u32]) {
    let mut unexpected_changes = 0;
    let mut wrong_commits = 0;
    // Escape only clears an active auxiliary segment. Finish the seed composition first.
    let initial = cold
        .iter()
        .flat_map(|p| &p.candidates)
        .nth(choices[0] as usize)
        .unwrap();
    assert!(host.replay(&select_event(choices[0])).commit == initial.text);
    for round in 0..100 {
        let actual = host.all_pages(first_page(host, keys));
        if actual != cold {
            eprintln!("keys={keys:?} mismatch at {round}");
        }
        unexpected_changes += usize::from(actual != cold);
        let index = choices[round % choices.len()];
        let expected = cold
            .iter()
            .flat_map(|p| &p.candidates)
            .nth(index as usize)
            .unwrap();
        let selected = host.replay(&select_event(index));
        wrong_commits += usize::from(selected.commit != expected.text);
    }
    assert_eq!(unexpected_changes, 0);
    assert_eq!(wrong_commits, 0);
}

fn record(pages: &[ReplayPage], digest: &mut DefaultHasher) {
    let mut seen = HashSet::new();
    for page in pages {
        (page.start, page.more).hash(digest);
        for item in &page.candidates {
            assert!(seen.insert(&item.text), "duplicate at page {}", page.start);
            (
                &item.text,
                item.key_span,
                item.kind,
                item.source,
                item.flags,
            )
                .hash(digest);
        }
    }
}

fn boundaries(archive: &Archive, digest: &mut DefaultHasher) {
    let host = archive.open_with_resources(None, true);
    // The official archive has no Wubi table. Failed activation must preserve the frame.
    let ok = first_page(&host, b"ok");
    // SAFETY: the handle is live and the preceding frame was copied.
    assert_eq!(
        unsafe { ffi::host::lx_host_set_scheme(host.0, LX_SCHEME_WUBI86) },
        LxStatus::NotFound
    );
    assert!(host.replay(&noop_refresh()) == ok);
    let pages = host.all_pages(ok);
    assert_ne!(pages[0].candidates[0].flags & LX_CAND_FLAG_ENGLISH, 0);
    assert_eq!(pages[0].candidates[2].kind, LX_CAND_KIND_EMOJI);
    repeat(&host, b"ok", &pages, &[0, 2]);
    record(&pages, digest);
    for (keys, target) in [("xian", "先"), ("xi'an", "西安"), ("nigao", "你好")] {
        let pages = host.all_pages(first_page(&host, keys.as_bytes()));
        let index = position(&pages, target).unwrap_or_else(|| panic!("missing {keys} target"));
        repeat(&host, keys.as_bytes(), &pages, &[index]);
        record(&pages, digest);
    }
    mixed_prefix(&host, digest);
    auxiliary(archive, digest);
    wubi_fixture(archive, digest);
}

fn auxiliary(archive: &Archive, digest: &mut DefaultHasher) {
    use ffi::host::auxiliary::*;
    let host = archive.open(None);
    let path = archive.root.join("aux-strokes.tsv");
    let path = lx_bytes(path.to_str().unwrap());
    let config = LxAuxiliaryConfig {
        size: size_of::<LxAuxiliaryConfig>() as u32,
        version: LX_AUXILIARY_VERSION,
        enabled: 1,
        trigger: u32::from(b';'),
        show_annotations: 1,
        keep_empty: 1,
        reserved0: 0,
        reserved1: 0,
    };
    let mut stats = std::mem::MaybeUninit::uninit();
    // SAFETY: paths, handle, configuration and output storage remain live for both calls.
    unsafe {
        assert_eq!(
            lx_host_load_auxiliary_table(
                host.0,
                path,
                LX_AUXILIARY_RULE_STROKE,
                stats.as_mut_ptr()
            ),
            LxStatus::Ok
        );
        assert_eq!(lx_host_set_auxiliary_config(host.0, &config), LxStatus::Ok);
    }
    let keys = b"ni;pspzn";
    let pages = host.all_pages(first_page(&host, keys));
    let index = position(&pages, "你").unwrap();
    repeat(&host, keys, &pages, &[index]);
    record(&pages, digest);
}

impl Archive<'_> {
    pub(super) fn open(&self, learning: Option<&Path>) -> HostHandle {
        self.open_with_resources(learning, false)
    }

    fn open_with_resources(&self, learning: Option<&Path>, mixed: bool) -> HostHandle {
        let english = self.root.join("english-words.tsv");
        let emoji = self.root.join("emoji-annotations.tsv");
        let base = self.root.join("base.lx");
        let domain = self.root.join("domain.lx");
        let mut cfg = config(&base);
        cfg.page_size = PAGE_SIZE;
        cfg.scheme = self.scheme as u32;
        if mixed {
            cfg.english_path = lx_bytes(english.to_str().unwrap());
            cfg.emoji_path = lx_bytes(emoji.to_str().unwrap());
        }
        if let Some(dir) = learning {
            cfg.learn_dir = lx_bytes(dir.to_str().unwrap());
        }
        let extension = if self.domain {
            lx_bytes(domain.to_str().unwrap())
        } else {
            empty_bytes()
        };
        let mut host = ptr::null_mut();
        // SAFETY: the path buffers and out pointer outlive this synchronous call.
        assert_eq!(
            unsafe { lx_host_create_with_domain(&cfg, extension, &mut host) },
            LxStatus::Ok
        );
        assert!(!host.is_null());
        HostHandle(host)
    }
}

fn mixed_prefix(host: &HostHandle, digest: &mut DefaultHasher) {
    let mut cold = None;
    for _ in 0..100 {
        let pages = host.all_pages(first_page(host, b"woapp"));
        let index = position(&pages, "我").unwrap();
        let suffix = host.replay(&select_event(index));
        assert!(suffix.commit.is_empty());
        let suffix = host.all_pages(suffix);
        assert_ne!(suffix[0].candidates[0].flags & LX_CAND_FLAG_ENGLISH, 0);
        assert!(host.replay(&select_event(0)).commit == "我app");
        if let Some((before, after)) = &cold {
            assert!(&pages == before && &suffix == after);
        } else {
            record(&pages, digest);
            record(&suffix, digest);
            cold = Some((pages, suffix));
        }
    }
}

// The archive has no Wubi table. Exercise successful Wubi selection with a private fixture.
fn wubi_fixture(archive: &Archive, digest: &mut DefaultHasher) {
    use dict::wubi::{Wubi86Row, Wubi86Table};
    let domain = archive.root.join("domain.lx");
    let base = Base::open_with_domain(
        &archive.root.join("base.lx"),
        archive.domain.then_some(&domain),
    )
    .unwrap();
    let mut engine = Engine::new(base, EngineConfig::new(InputScheme::QuanPin));
    let rows = [("低", 1), ("高", 2)].map(|(text, weight)| Wubi86Row {
        code: "ab".into(),
        text: text.into(),
        weight,
    });
    let table = Wubi86Table::from_bytes(Wubi86Table::encode(&rows, 1).unwrap()).unwrap();
    engine.replace_wubi86_table(Some(std::sync::Arc::new(table)));
    engine.set_wubi86().unwrap();
    for _ in 0..100 {
        engine.handle(KeyEvent::Char(b'a'));
        let frame = engine.handle(KeyEvent::Char(b'b'));
        let order: Vec<_> = frame
            .candidates
            .iter()
            .map(|item| engine.resolve(&item.text))
            .collect();
        assert_eq!(order, ["高", "低"]);
        order.hash(digest);
        assert_eq!(
            engine.handle(KeyEvent::Digit(b'2')).commit.as_deref(),
            Some("低")
        );
    }
}
