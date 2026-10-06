# D 批公开证据索引

原始文件在本地归档中；本页命令仅替换机器相关根，不修改原收据。
完整 JSON 保存输入、结果、源码、二进制和原/公开表示各自的 SHA。

复跑：检出组内源码提交，按 roots 设置本地映射；materialize 生成新配置，
使用新 build 收据和新 run 输出。归档命令用于历史核对，不能直接复用旧成功目录。

符号根：{"ARCHIVE": "local evidence/input root", "REPO": "repository checkout", "EXTERNAL_0": "local evidence/input root"}

覆盖：{"expected": {"measurements": 8, "generations": 6, "spelling_subruns": 12, "learning_subruns": 150, "gates": 9, "preparation_commands": 3, "summary_rows": 36}, "observed": {"measurements": 8, "generations": 6, "spelling_subruns": 12, "learning_subruns": 150, "gates": 9, "preparation_commands": 3, "summary_rows": 36}}

## 逐组配置与完整命令

- [evidence/gates/audit → experiments/fixture-v3/learning-matrix/subrun-00010](2026-09-30-d-evidence-groups/001.md)
- [experiments/fixture-v3/learning-matrix/subrun-00011 → experiments/fixture-v3/learning-matrix/subrun-00030](2026-09-30-d-evidence-groups/002.md)
- [experiments/fixture-v3/learning-matrix/subrun-00031 → experiments/fixture-v3/learning-matrix/subrun-00050](2026-09-30-d-evidence-groups/003.md)
- [experiments/fixture-v3/learning-matrix/subrun-00051 → experiments/fixture-v3/learning-matrix/subrun-00070](2026-09-30-d-evidence-groups/004.md)
- [experiments/fixture-v3/learning-matrix/subrun-00071 → experiments/fixture-v3/learning-matrix/subrun-00090](2026-09-30-d-evidence-groups/005.md)
- [experiments/fixture-v3/learning-matrix/subrun-00091 → experiments/fixture-v3/learning-matrix/subrun-00110](2026-09-30-d-evidence-groups/006.md)
- [experiments/fixture-v3/learning-matrix/subrun-00111 → experiments/fixture-v3/learning-matrix/subrun-00130](2026-09-30-d-evidence-groups/007.md)
- [experiments/fixture-v3/learning-matrix/subrun-00131 → experiments/fixture-v3/learning-matrix/subrun-00150](2026-09-30-d-evidence-groups/008.md)
- [experiments/fixture-v3/spelling-matrix → experiments/long-48-quanpin-v3](2026-09-30-d-evidence-groups/009.md)
- [experiments/long-48-xiaohe-v3 → experiments/fixture-v2/learning-matrix/subrun-00004](2026-09-30-d-evidence-groups/010.md)
- [experiments/fixture-v2/learning-matrix/subrun-00005 → experiments/fixture-v2/learning-matrix/subrun-00024](2026-09-30-d-evidence-groups/011.md)
- [experiments/fixture-v2/learning-matrix/subrun-00025 → experiments/fixture-v2/learning-matrix/subrun-00044](2026-09-30-d-evidence-groups/012.md)
- [experiments/fixture-v2/learning-matrix/subrun-00045 → experiments/fixture-v2/learning-matrix/subrun-00064](2026-09-30-d-evidence-groups/013.md)
- [experiments/fixture-v2/learning-matrix/subrun-00065 → experiments/fixture-v2/learning-matrix/subrun-00084](2026-09-30-d-evidence-groups/014.md)
- [experiments/fixture-v2/learning-matrix/subrun-00085 → experiments/fixture-v2/learning-matrix/subrun-00104](2026-09-30-d-evidence-groups/015.md)
- [experiments/fixture-v2/learning-matrix/subrun-00105 → experiments/fixture-v2/learning-matrix/subrun-00124](2026-09-30-d-evidence-groups/016.md)
- [experiments/fixture-v2/learning-matrix/subrun-00125 → experiments/fixture-v2/learning-matrix/subrun-00144](2026-09-30-d-evidence-groups/017.md)
- [experiments/fixture-v2/learning-matrix/subrun-00145 → experiments/fixture-v2/spelling-matrix/subrun-00010](2026-09-30-d-evidence-groups/018.md)
- [experiments/fixture-v2/spelling-matrix/subrun-00011 → experiments/fixture/learning-matrix/subrun-00017](2026-09-30-d-evidence-groups/019.md)
- [experiments/fixture/learning-matrix/subrun-00018 → experiments/fixture/learning-matrix/subrun-00037](2026-09-30-d-evidence-groups/020.md)
- [experiments/fixture/learning-matrix/subrun-00038 → experiments/fixture/learning-matrix/subrun-00057](2026-09-30-d-evidence-groups/021.md)
- [experiments/fixture/learning-matrix/subrun-00058 → experiments/fixture/learning-matrix/subrun-00077](2026-09-30-d-evidence-groups/022.md)
- [experiments/fixture/learning-matrix/subrun-00078 → experiments/fixture/learning-matrix/subrun-00097](2026-09-30-d-evidence-groups/023.md)
- [experiments/fixture/learning-matrix/subrun-00098 → experiments/fixture/learning-matrix/subrun-00117](2026-09-30-d-evidence-groups/024.md)
- [experiments/fixture/learning-matrix/subrun-00118 → experiments/fixture/learning-matrix/subrun-00137](2026-09-30-d-evidence-groups/025.md)
- [experiments/fixture/learning-matrix/subrun-00138 → experiments/fixture/spelling-matrix/subrun-00003](2026-09-30-d-evidence-groups/026.md)
- [experiments/fixture/spelling-matrix/subrun-00004 → experiments/hand-learn-xiaohe-v2](2026-09-30-d-evidence-groups/027.md)
- [experiments/long-48-quanpin → experiments/neighbor-x-v2-2](2026-09-30-d-evidence-groups/028.md)
