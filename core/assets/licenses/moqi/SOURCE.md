# moqima-tables（墨奇码表）

- 上游：https://github.com/gaboolic/moqima-tables
- 钉死版本：commit `405a7ca94886f265a00df45dcac2fed245b5bbe1`（默认分支 `main`，2026-12-17
  13:21:01 +0000，提交说明 `Initial commit [skip ci]`）。
- 许可：MIT（依据：仓库根目录 `LICENSE`，原文副本见同目录 `LICENSE`，SHA-256
  `38df95976ee2af13c6782bbddbb6048d5a4ac0496505591a1e3abfcac3a430cc`）。
- 取用范围：墨奇码制的定义与出处证明。码表数据本身取自万象仓库 `custom/aux_code.csv` 的
  「墨奇」列（该文件按 CC-BY-4.0 发布，见 `core/assets/licenses/rime-wanxiang/`），
  由 `core/tools/auxiliary/build_wanxiang.py` 转成 `文字<TAB>码` 两列码表。

## 产物许可后果

- 墨奇辅助码表（`moqi`）的码值数据继承万象仓库的 CC-BY-4.0 义务（署名见
  `NOTICE-moqi.txt`），码制名称与规则出处由本仓库的 MIT 文本覆盖。
- MIT 允许再分发与再许可，因此码表可以随官方版本分发；CC-BY-4.0 要求署名，
  所以官方包必须携带 `NOTICE-moqi.txt` 指明来源仓库、固定提交与许可。

## 排除的文件（取用范围的边界）

- 仓库中除 `LICENSE` 外的其他文件不取用：墨奇辅助码表只需要码制出处，不需要该仓库的
  其他词表、配置或构建脚本。
