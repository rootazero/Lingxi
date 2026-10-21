# typos 词典数据

- 上游：https://github.com/crate-ci/typos
- 钉死版本：commit `b41eb62e9a8096c9ba6636e2365d3f56018a203c`
- 许可：MIT（依据：仓库根 `LICENSE-MIT` 文件，`Copyright (c) Individual contributors`；
  2026-10-21 核对
  `https://raw.githubusercontent.com/crate-ci/typos/b41eb62e9a8096c9ba6636e2365d3f56018a203c/LICENSE-MIT`，
  与本目录 `LICENSE` 逐字一致）
- 取用范围：
  - `crates/typos-dict/assets/words.csv` —— 错拼→正确拼写对照
  - `crates/typos-dict/assets/english.csv` —— 纯词表
  - `crates/typos-dict/assets/allowed.csv` —— 放行词表
- 说明：只取拼写数据，不引入 typos 工具的任何代码；错拼对照表单独产出，不与普通词表
  混用。
