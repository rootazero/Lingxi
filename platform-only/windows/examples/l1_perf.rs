use lingxi_windows::{
    ConfigStore, DesktopConfig, DesktopKey, HostPaths, ResourcePaths, WindowsHost,
};
use std::fs;
use std::path::Path;
use std::time::Instant;

fn main() {
    let dir = std::env::temp_dir().join(format!("lingxi-native-perf-{}", std::process::id()));
    let learning_dir = dir.join("learning");
    fs::create_dir_all(&learning_dir).unwrap();
    let resources =
        ResourcePaths::resolve_development(&Path::new(env!("CARGO_MANIFEST_DIR")).join("../.."))
            .unwrap();
    let mut config = DesktopConfig::default();
    config.learning_paused = true;
    let mut host = WindowsHost::create(
        config,
        HostPaths {
            resources,
            learning_dir,
            config: ConfigStore::at(dir.join("config.json")),
        },
    );
    let escape = DesktopKey {
        key: "Escape".into(),
        text: "Escape".into(),
        shift: false,
        ctrl: false,
        alt: false,
    };
    let n = DesktopKey {
        key: "n".into(),
        text: "n".into(),
        shift: false,
        ctrl: false,
        alt: false,
    };
    for _ in 0..20 {
        host.process_key(escape.clone());
        assert!(!host.process_key(n.clone()).candidates.is_empty());
    }
    let mut samples = Vec::new();
    for _ in 0..201 {
        host.process_key(escape.clone());
        let start = Instant::now();
        let snapshot = host.process_key(n.clone());
        samples.push(start.elapsed().as_secs_f64() * 1000.0);
        assert!(!snapshot.candidates.is_empty());
    }
    samples.sort_by(f64::total_cmp);
    let percentile = |p: f64| samples[((samples.len() - 1) as f64 * p).round() as usize];
    println!("{{\"mode\":\"release\",\"samples\":{},\"scope\":\"WindowsHost::process_key plus owned snapshot; excludes NSH rendering\",\"p50_ms\":{:.6},\"p95_ms\":{:.6},\"p99_ms\":{:.6},\"max_ms\":{:.6}}}", samples.len(), percentile(0.50), percentile(0.95), percentile(0.99), samples[samples.len() - 1]);
    drop(host);
    let _ = fs::remove_dir_all(dir);
}
