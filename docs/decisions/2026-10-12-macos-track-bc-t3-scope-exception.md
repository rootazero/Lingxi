# 2026-10-12 Track B/C Task 3 范围例外（Lead 裁决，未询问用户，记为假设）

plan Task 3 列 `core/crates/ffi/src/ai_wire.rs` 单文件。20 events + 15 effects + Result 的 LE codec 预计超过 core/CLAUDE.md 单文件 800 行上限。裁决：`ffi::ai_wire` 允许实现为目录模块 `core/crates/ffi/src/ai_wire/`（mod.rs + 按职责拆分的子文件，如 reader/writer 原语、event、result、effect），模块路径与公开 API 不变，每文件 ≤800 行。不新增其他越界文件；旧 ABI、旧 header 不变。若用户否决，可改为单文件并调整上限。
