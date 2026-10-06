# E 批公开证据索引

原始文件在本地归档中；本页命令仅替换机器相关根，不修改原收据。
完整 JSON 保存输入、结果、源码、二进制和原/公开表示各自的 SHA。

复跑：检出组内源码提交，按 roots 设置本地映射；materialize 生成新配置，
使用新 build 收据和新 run 输出。归档命令用于历史核对，不能直接复用旧成功目录。

符号根：{"ARCHIVE": "local evidence/input root", "REPO": "repository checkout", "EXTERNAL_0": "local evidence/input root"}

覆盖：{"expected": {"spelling_subruns": 214, "learning_subruns": 152, "interaction_subruns": 14, "quality_runs": 68, "updates_runs": 40, "current_errors": 140, "historical_errors": 140, "accepted_gates": 9, "preserved_binaries": 12, "bench_commands": 8, "memory_commands": 18, "highwater_commands": 9}, "observed": {"spelling_subruns": 214, "learning_subruns": 152, "interaction_subruns": 14, "quality_runs": 68, "updates_runs": 40, "current_errors": 140, "historical_errors": 140, "accepted_gates": 9, "preserved_binaries": 12, "bench_commands": 8, "memory_commands": 18, "highwater_commands": 9}}

## 逐组配置与完整命令

- [e-archive → e-batch/inputs/heldout-lccc-development-eligible-quanpin-fuzzy](2026-09-30-e-evidence-groups/001.md)
- [e-batch/inputs/heldout-lccc-development-eligible-quanpin-neighbor → e-batch/performance/commands/initial/completion-quanpin](2026-09-30-e-evidence-groups/002.md)
- [e-batch/performance/commands/initial/completion-xiaohe → e-batch/performance/commands/initial/memory-mixed-2-long](2026-09-30-e-evidence-groups/003.md)
- [e-batch/performance/commands/initial/memory-mixed-3-learner → e-batch/quality/clean-quanpin-learner-all](2026-09-30-e-evidence-groups/004.md)
- [e-batch/quality/clean-quanpin-learner-correction → e-batch/quality/fuzzy-quanpin-learner-subset](2026-09-30-e-evidence-groups/005.md)
- [e-batch/quality/fuzzy-xiaohe-cold-all → e-batch/quality/heldout-wiki-acceptance-xiaohe](2026-09-30-e-evidence-groups/006.md)
- [e-batch/quality/heldout-wiki-quanpin → e-batch/quality/neighbor-xiaohe-cold-on](2026-09-30-e-evidence-groups/007.md)
- [e-batch/quality/neighbor-xiaohe-learner-off → e-batch/scans-v2/learning-matrix/subrun-00001](2026-09-30-e-evidence-groups/008.md)
- [e-batch/scans-v2/learning-matrix/subrun-00002 → e-batch/scans-v2/learning-matrix/subrun-00021](2026-09-30-e-evidence-groups/009.md)
- [e-batch/scans-v2/learning-matrix/subrun-00022 → e-batch/scans-v2/learning-matrix/subrun-00041](2026-09-30-e-evidence-groups/010.md)
- [e-batch/scans-v2/learning-matrix/subrun-00042 → e-batch/scans-v2/learning-matrix/subrun-00061](2026-09-30-e-evidence-groups/011.md)
- [e-batch/scans-v2/learning-matrix/subrun-00062 → e-batch/scans-v2/learning-matrix/subrun-00081](2026-09-30-e-evidence-groups/012.md)
- [e-batch/scans-v2/learning-matrix/subrun-00082 → e-batch/scans-v2/learning-matrix/subrun-00101](2026-09-30-e-evidence-groups/013.md)
- [e-batch/scans-v2/learning-matrix/subrun-00102 → e-batch/scans-v2/learning-matrix/subrun-00121](2026-09-30-e-evidence-groups/014.md)
- [e-batch/scans-v2/learning-matrix/subrun-00122 → e-batch/scans-v2/learning-matrix/subrun-00141](2026-09-30-e-evidence-groups/015.md)
- [e-batch/scans-v2/learning-matrix/subrun-00142 → e-batch/scans-v2/spelling-matrix/subrun-00008](2026-09-30-e-evidence-groups/016.md)
- [e-batch/scans-v2/spelling-matrix/subrun-00009 → e-batch/scans-v2/spelling-matrix/subrun-00028](2026-09-30-e-evidence-groups/017.md)
- [e-batch/scans-v2/spelling-matrix/subrun-00029 → e-batch/scans-v2/spelling-matrix/subrun-00048](2026-09-30-e-evidence-groups/018.md)
- [e-batch/scans-v2/spelling-matrix/subrun-00049 → e-batch/scans-v2/spelling-matrix/subrun-00068](2026-09-30-e-evidence-groups/019.md)
- [e-batch/scans-v2/spelling-matrix/subrun-00069 → e-batch/scans-v2/spelling-matrix/subrun-00088](2026-09-30-e-evidence-groups/020.md)
- [e-batch/scans-v2/spelling-matrix/subrun-00089 → e-batch/scans-v2/spelling-matrix/subrun-00108](2026-09-30-e-evidence-groups/021.md)
- [e-batch/scans-v2/spelling-matrix/subrun-00109 → e-batch/scans-v2/spelling-matrix/subrun-00128](2026-09-30-e-evidence-groups/022.md)
- [e-batch/scans-v2/spelling-matrix/subrun-00129 → e-batch/scans-v2/spelling-matrix/subrun-00148](2026-09-30-e-evidence-groups/023.md)
- [e-batch/scans-v2/spelling-matrix/subrun-00149 → e-batch/scans-v2/spelling-matrix/subrun-00168](2026-09-30-e-evidence-groups/024.md)
- [e-batch/scans-v2/spelling-matrix/subrun-00169 → e-batch/scans-v2/spelling-matrix/subrun-00188](2026-09-30-e-evidence-groups/025.md)
- [e-batch/scans-v2/spelling-matrix/subrun-00189 → e-batch/scans-v2/spelling-matrix/subrun-00208](2026-09-30-e-evidence-groups/026.md)
- [e-batch/scans-v2/spelling-matrix/subrun-00209 → e-batch/update-switches/clean-xiaohe-all-updates-off](2026-09-30-e-evidence-groups/027.md)
- [e-batch/update-switches/clean-xiaohe-all-updates-on → e-batch/update-switches/neighbor-quanpin-off-updates-off](2026-09-30-e-evidence-groups/028.md)
- [e-batch/update-switches/neighbor-quanpin-off-updates-on → e-batch/scripts/finish_scan.py](2026-09-30-e-evidence-groups/029.md)
- [e-batch/scripts/make_final_report.py → e-batch/gates/commands/initial/diff](2026-09-30-e-evidence-groups/030.md)
- [e-batch/gates/commands/initial/experiments → e-batch/scans/spelling-matrix/subrun-00015](2026-09-30-e-evidence-groups/031.md)
- [e-batch/scans/spelling-matrix/subrun-00016 → e-batch/scans/spelling-matrix/subrun-00028](2026-09-30-e-evidence-groups/032.md)
