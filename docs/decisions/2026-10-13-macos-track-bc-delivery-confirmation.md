# 2026-10-13 Track B/C 交付检查点：用户确认

用户回复「确认，复查通过后直接部署」，确认以下事项（T9 全分支复核 APPROVE-FOR-CHECKPOINT 之后）：

1. 契约 `docs/superpowers/specs/2026-10-12-macos-track-bc-contract-design.md` §12「2026-10-13 修订（实施回写）」全部条目，包括落盘推迟到组成结束、上屏回执报 Unknown 两项 Track A 行为变化。
2. 计划 `docs/superpowers/plans/2026-10-12-macos-track-bc-ai.md` 在 G0 批准后为 T1 加注 voice 例外（SHA `9cde0ca1…` → `4521fc79…`）。
3. T5 后与 T9 后的合并 main、release 构建与安装（`72590b5`、`72767ae`）。
4. 各任务范围例外中的 Lead 假设（`docs/decisions/2026-10-12-macos-track-bc-t{1..8}-scope-exception.md`）。
5. 登记残余知情：M1 发布失败后 UI/host 顺序可能不一致、M4 无 InputController 级测试、M5 FM 无物理超时、L1–L6。

偏好：此后复核通过即可直接合并、构建、安装，无需再次询问。

仍未授权（不因本确认而解锁）：native Apple Foundation Models 质量/性能测量、IMK/TextEdit G4 Apply、Wokey 正式发送与服务端隐私、host p99/功耗实测。
