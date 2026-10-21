//! 临时诊断探针（可删除）。
//!
//! Rust 侧没有日志依赖，而宿主进程的 stdout/stderr 在 launchd 下不可靠。
//! 这里用最笨但确定有效的办法：只有设置了 `LINGXI_AI_PROBE` 环境变量时，
//! 才把一行文本追加到该变量指向的文件。未设置时零开销、零副作用。
//!
//! 用法：
//! ```sh
//! launchctl setenv LINGXI_AI_PROBE /tmp/lx-ai-probe.log
//! ```

use std::io::Write;

fn enabled_path() -> Option<std::ffi::OsString> {
    std::env::var_os("LINGXI_AI_PROBE")
}

pub(crate) fn probe(args: std::fmt::Arguments<'_>) {
    let Some(path) = enabled_path() else {
        return;
    };
    let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
    else {
        return;
    };
    let _ = writeln!(file, "{args}");
}

macro_rules! ai_probe {
    ($($arg:tt)*) => {
        $crate::probe::probe(format_args!($($arg)*))
    };
}
pub(crate) use ai_probe;
