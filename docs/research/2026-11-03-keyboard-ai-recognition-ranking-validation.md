# 键盘输入 AI 识别与排序验证报告

日期：2026-11-03
工作树：`/Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ai`
分支：`keyboard-ai`
基线：`7b66b5d docs(ai): plan expression recognition and candidate preference`

## 目标

针对三个真实回归案例优化 L2：

- `yihangbailu`：识别并补全 `一行白鹭上青天`。
- `wuyanjianjiangdongfulao`：在同音候选中优先 `无颜见江东父老`，避免 `无言见江东父老`。
- QuanPin 与 Xiaohe 的 `你偎倚在我怀里`：保留完整输入并正确处理 `偎`、`倚`。

实现遵循已批准设计：保留 L1 和现有 wire schema，表达式补全仍是可选补充；完整、已由本地引擎证明的 Exact 输入可以走独立的 context-free preference 分支；原始 L1 候选紧随其后；不把模型 confidence 当作语义证明；不移除隐私、敏感输入、导航冻结和选择失效保护。

## 实现

### 候选槽位与表达式补全

`1b2499e fix(ai): reserve supplement slots for expression completion`：

- 内部四候选上限保留唯一的 `ExpressionCompletion`，避免它被普通 Exact 候选挤掉。
- 可见补充槽位先选择未出现在 L1 首行的 Exact recognition，再选择一个表达式补全。
- 一槽位时优先未见过的完整识别，否则选择补全。
- L1 保持 append-only，候选文本先去重；Space 不被表达式补全接管。

### 完整 Exact preference

`42680f0 feat(ffi): enable complete exact promotion`：

- 对至少 4 个 typed syllables、拥有完整 raw span、请求绑定 stamp/pinyin 且通过真实 Rust local proof 的 Exact 候选，启用独立 context-free promotion 分支。
- legacy 短词 promotion 继续要求 context、局部规则和已测量 calibration；默认未测量状态仍对这条旧路径 fail-closed。
- 完整 Exact 分支只 veto 已测出的敏感、习惯或 runner-up 冲突，不制造统计数据，也不使用模型 confidence 证明语义。
- 使用 `Engine::l2_request_pinyin()`，因此 Xiaohe 的 raw input 不再拿 display pinyin 比较。
- promoted L2 token 与 supplement overlay 分离；promotion 不占用补充槽位，零补充候选时仍生成合法的 pending projection；输入变化、generation、navigation 和 deadline 仍会使 token 失效。
- 相关真实引擎测试覆盖 QuanPin/Xiaohe、无 context/无 calibration、补全共存、提交、输入变化失效和 token 清理。

### Cloud contract 与真实资源测试

- Cloud prompt 改为要求 whole-input recognition、有限的 phonetic correction、最多一个 generic fixed-expression completion，以及最多一个针对 L1 首候选的 semantic preference。
- 仅完整、至少四个 canonical syllables 的 promote decision 可以省略 quote；有 quote 时仍必须是本地已提交文本中的精确片段；supplement 仍必须有已验证 context。
- 保留 schema v1、边界检查、Han-only/local proof、timing-gated bounded continuation、无开放式生成和无 Space takeover。
- Track B 报告用例保留原有 8 个历史 probe，并增加 `无颜见江东父老`、QuanPin `你偎倚在我怀里` 和 Xiaohe probe，共 11 个。真实资源模式只使用可读的 base/domain `.lx`，不会调用 `fixtureDictionary`。
- 真实字典 reload 后重新 `h.activate()`，避免测试 harness 的旧 activation/session 关系使请求在 provider admission 之前消失。

## 验证结果

### 离线测试

在 `apple/macos`：

```text
swift test --package-path . --filter CloudCodecTests
88 tests passed

swift test --package-path . --filter GeneralExpressionQualityTests
11 executed, 7 intentional skips, 0 failures
```

在 `core`，所有 Cargo 命令均通过 `/tmp/lingxi-cargo.lock` 和 `/tmp/lingxi-cargo-guard.sh`：

```text
cargo fmt --all
cargo test -p ai -p ffi
```

AI/FFI unit、integration、doc tests 全部通过；FFI lib tests 为 214 passed；没有 FAILED 或 error。`git diff --check` 通过。

### 真实资源与配置 provider

命令使用现有隔离配置、生产 privacy/consent/URLSession transport，以及显式的 managed `base.lx` 和 `domain.lx`；没有直接读取或打印 API key，也没有发起 ad-hoc provider 请求。运行了 4 个当前回归案例、每个 3 次，共 96 个阶段单元，耗时 17.704 秒：

```text
96/96 stage cells
missing cells: 0
synthetic_fixture_proposals: false
provider: configured-cloud
model: deepseek-flash
prompt_hash: dd21f8be875d091fcf6e7409ac1fa461440451bb8e510ec01a9f3506732740e0
```

结果来自 `/tmp/lingxi-task4-real-final.jsonl`：

| 输入 | provider / local path | 当前结果 |
| --- | --- | --- |
| `yihangbailu` | provider 返回 `一行白鹭`，偶尔返回 `以行拜鲁`、`以行拜伦`；没有返回目标长句 | L1 首候选为 `一行白鹭`；`一行白鹭上青天` 的可见字样来自 L1 词库，不是本轮 AI completion。 |
| `wuyanjianjiangdongfulao` | 三次均返回 `无颜见江东父老`；完整 Exact local proof/promotion 路径生效 | `无颜见江东父老` 成为 effective first。它不出现在 supplement 列表是预期行为，因为 promoted token 使用独立 token domain。 |
| QuanPin `niweiyizaiwohuaili` | 两次返回 `你为一在我怀里`，一次返回 `你偎依在我怀里` | `你偎倚在我怀里` 没有被 provider 返回；错误候选没有通过目标完整路径，effective first 仍是 L1。`依` 与目标 `倚` 的差异是 provider 识别/选字问题。 |
| Xiaohe `niwwyizdwohkli` | 两次返回 `你为一在我怀里`；第三次还返回 `你为一在我槐里`、`你为一在我怀利` | 本地只证明了 `你为一在我怀利`，但它没有成为 effective first；当前 Xiaohe provider 识别仍错误，raw pinyin admission 本身正常。 |

此结果说明本次实现修复了本地 Exact promotion 和候选槽位保护，但不能凭本地读音证明器解决 provider 的语义识别错误，也不能在 provider 从未返回目标时生成答案。

真实诊断输出的 `learned/reloaded` 列为空，因为当前诊断 selector 只选择 `panel.l2Supplements`；context-free promoted target 在独立 token domain 中。这不是学习成功或失败的证据，后续若要验收 promotion learning，需要单独选择并记录 promotion token。

### 性能

报告：`/tmp/lingxi-task9/keyboard-ai-profile-20261103/summary.json`。七个场景各有 1100 个 provider request，0 missing，0 lifecycle rejection。未启用 allocation mode 的结果：

- host key P95/P99：`0.022334/0.02575 ms` 至 `0.205584/0.2145 ms`。
- offscreen first candidate P95/P99：`2.461458/3.904917 ms` 至 `8.015875/10.473458 ms`。
- L2 validate/apply P95/P99：`0.123709/0.14825 ms` 至 `0.483666/0.828417 ms`。
- RSS：`116–128 MB`。

均低于项目基线 key ≤5 ms、first candidate ≤20 ms、L2 ≤2 ms。allocation mode 仅用于观察，不计入 latency acceptance。

## 限制与后续风险

1. Provider 仍未稳定返回 `一行白鹭上青天`，也未稳定返回 `你偎倚在我怀里`；这需要继续优化模型提示、输入识别或 provider 选择，不能靠放宽本地 proof 解决。
2. `无颜` 与 `无言` 具有相同拼音；本地 proof 只能证明读音和 key coverage，不能证明语义正确。当前三次 provider 结果均正确，但这不是语义安全的统计结论。
3. 真实诊断尚未覆盖 promotion token 的学习/重载选择，所以 `learned/reloaded` 不能作为该路径的验收证据。
4. 本轮独立审查没有形成可交付结果：两次 reviewer 运行超时/无最终回复，最后一次聚焦运行只返回了与代码实际分支不符的 budget 误判，没有作为通过依据。Rust/Swift 测试、真实资源输出和主 Agent 的逐文件检查是当前验收依据。
5. 本报告没有声称安装包已更新；没有安装、替换输入法、合并或推送。

## 文件与输出

- 实现 commits：`1b2499e`、`42680f0`。
- 真实资源结果：`/tmp/lingxi-task4-real-final.jsonl`。
- 性能结果：`/tmp/lingxi-task9/keyboard-ai-profile-20261103/summary.json`。
- 当前 worktree：`/Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ai`。

本报告只记录当前工作树的实现和验证证据，不把旧的 synthetic fixture proposal 当作 installed-resource model quality 证据。
