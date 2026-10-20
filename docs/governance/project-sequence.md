# 子项目顺序（暂不生效）

> **本文件已从 `CLAUDE.md` 迁出**（2026-10-20 修订）。当前灵犀项目按"完成一个、在宪法里放一条"的方式推进，CLAUDE.md 不再硬性规定全部子项目顺序；本文件内容仅作历史与设计意图保留参考，不引用、不链接。

---

## 子项目顺序（迁自 `CLAUDE.md` §9，2026-09-23 修订）

```
现状：引擎分期 0–3.5 已合入 main
1. 引擎分期 4：学习与落盘（learning、Learner）
   写 spec 时先裁决停放项：§7.3 整句按 exact_keys 分层缺陷、补全进不了首页、librime 两条排序规则
2. ffi + macOS 薄宿主（只接 Track A）
   交付：能日常使用、像素级复刻系统简体拼音候选窗 / 内联 preedit / 快捷键的离线输入法
   spec：Rust ffi spec（docs/superpowers/specs/）+ 平台宿主 spec（docs/superpowers/specs/）
3. ai 编排运行时 + macOS 第一个 Provider（Apple Foundation Models）
   交付：Track B L2.A 首行末尾 1–2 替换槽位（候选词补充）、Track B L2.B 风险约束首词置换、显式 Track C L3 改写（Edit Transaction）、L4 主动触发的剪贴板一键回复与用户授权的聊天记忆（2026-10-18 修订：原写「Track B 重排（SentenceScorer）、Continuation、Track C 改写 / 纠错」；重排与独立 Continuation 已废止，见 1018 spec；2026-10-20 v2.0 进一步撤销 1018 引入的候选区上方联想区、新增 L2.B 首词置换与 L4 一键回复，见 v2.0 规范）
   spec：Rust ai spec + 平台 provider spec
4. 引擎分期 5 性能收口（SpanCache、bench、λ / backoff 调参）；可与 3 穿插；真机数字回填引擎 spec §4
5. macOS 语音：SpeechProvider + 精炼流水线
6. iOS：键盘扩展（内存 spike、听写 + 精炼）、主 App
```

- 2026-09-21 的「AI + 语音先于任何宿主」作废，理由见 `docs/decisions/2026-09-23-direction-revision.md` D4。
- 每个子项目各自 brainstorm 立 spec；不跨子项目偷跑。

---

**备注**：宪法层（`CLAUDE.md`、`AGENTS.md`、`core/CLAUDE.md`）不再硬性规定该顺序。子项目立项与排序记录在对应 spec / decision 与项目 `TODO` 中，按"完成一个、宪法收一条"维护。
