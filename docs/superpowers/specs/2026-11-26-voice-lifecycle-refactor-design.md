# Lingxi 语音输入：会话所有权与可靠收尾

状态：设计待用户批准；已完成独立施工审阅。基线：`f46f1d2e`，隔离分支 `refactor/voice-architecture`。

## 目标和边界

把现有的快捷键或录音按钮 → Apple 离线识别 → Rust 文本状态与可选精炼 → 安全上屏链路接稳。优先解决松开后卡在收尾、旧任务影响新录音以及错误难以定位的问题。语音仍独立于键盘组合、L1/L2、中文学习；不更换 Apple Speech、不加云端 ASR、不加 Tokio/Rayon、不扩大平台、输出、剪贴板或数据授权。

用户已选择**新录音优先**：新一轮取代旧一轮。旧轮立即失去预览、精炼结果和上屏资格，不保留历史或恢复项。旧采音与已占用的 Apple Speech 会话完成清理后，才可打开下一轮麦克风；新轮不等待旧文本精炼返回。已完成的真实写入不会撤销。

## 对比和方案

| 参考（源码版本） | 借鉴机制 | 灵犀如何采用 |
| --- | --- | --- |
| opentypeless `f5ad602`，`src-tauri/src/pipeline.rs:147,1515` | 明确流水线阶段，录音截止作为事件 | 保留 Rust 语音阶段和现有时钟注入；重复结束不能延长原期限 |
| hex `8eb6dacc`，`src/dictation.rs:1127,1984,2179` | 松键、词尾、短触和取消分别验证 | 回放覆盖排空与丢弃，保留现有短触语义；不引入其自管音频/流式引擎 |
| Handy `73cc8579`，`src-tauri/src/audio_toolkit/vad/smoothed.rs:27,54,104` | 平滑发声判断并保留边缘音频 | 用首尾字和短暂停顿验证原生 Provider；本轮不另加 VAD 或自动端点 |
| typeflux `a1af280a`，`Sources/Typeflux/Workflow/DictationOutputOptimizer.swift:19,44` | 知道可信插入位置时才看目标后缀 | 沿用目标校验；本轮不为标点优化读取周边文本 |
| OpenLess `c9d40c3`，`openless-all/app/crates/openless-core/src/voice_session.rs:43,48,115` | 将麦克风释放与后处理终结分开 | 先保护新一轮免受旧资源操作影响，不接受旧一轮写入；不采用重叠听写/恢复队列 |
| FluidVoice `695eb87`，`Sources/Fluid/Services/AudioCaptureReadinessGate.swift:29,44,107,114` | 首个 PCM 与准备完成区分，并校验会话/尝试 ID | Swift 本地诊断区分启动与首个成功交付的 PCM，不增加 Rust 音频负担 |

五个本地仓库先用 `graphify-out/graph.json` 定位，再核对源码。指定目录里没有 OpenLess；以其公开源码的只读检出补齐分析，该检出没有图谱。

- **只修单点**：改动最少，但结束命令、排空、迟到任务在两端仍是不同契约，随后容易复发。
- **先统一契约再连线（推荐）**：保留 Rust、共享 Swift 契约和既有适配器；先把终止、清理、发布接到可核对的共同规则，再补首帧诊断。风险集中在桥接、取消和时序，适合用确定性回放防回归。
- **换引擎/并行处理多轮**：独立控制 VAD 或保留上一轮结果，但需要重新设计采音、目标写回和隐私，且不符合本轮选定交互。

## 生命周期契约

### Rust：文本与期限

以 `core/crates/ai/src/voice/session.rs` 判定事件归属，以 `core/crates/ai/src/runtime/voice.rs` 推进状态。沿用现有 `VoiceTake`、事件序号、generation 和 C ABI。第一条被接受的 `Finish` 确定最终期限；同一轮以更高序号再次 `Finish` 时只确认序号，返回 `Applied` 且无 effects，不改期限、预览或终态统计，不重排唤醒或再次取消 provider 请求。相同/更低序号仍走既有去重和乱序规则。现有合法预览可刷新守护 generation，但不得推迟截止时间。保留已测试的语义：在定时器尚未封口时，真实 `Final` 可以先占终态；封口后迟到 `Final` 不再产生输出。`Finish` 不是发布授权：在写入前，`Cancel` 可中止收尾、唤醒、精炼和待发布结果；取消后再来的 `Finish` 不恢复旧轮。准备期间松键仍按两端现有行为取消；对准备/录制/收尾/完成/取消的处理不新增第二套 Rust 状态机。

### Swift：资源、状态与目标

1. `VoiceHost` 和 `IOSMainAppVoiceHost` 在收到新 `Start` 时，同步撤销上一轮的发布身份，并按既有路径向 Rust 发送取消/释放；不等麦克风清理。清理期间若有多个 `Start`，只接纳最后一个仍有效的意图。正常 `Finish` 排空当前录音和识别，`Cancel` 丢弃；平台端重复 `Finish` 只执行一次物理停止。发布身份与尚在清理的资源归属分开；停止与取消在实际操作资源时核对各自的录音 ID，不能仅在创建 `Task` 时判断。

   - **采音释放证据**：macOS 和 iOS 均以所属 take 的 stop/removeTap 完成且音频图释放为准，不以按钮状态、取消标记或 worker 唤醒为准；iOS 还要确认既有 `AVAudioSession` 停用成功。停用失败使用现有 `cleanupErrorCode`，下一次显式 `Start` 可先重试旧资源的停用；未确认不得打开新采音。
   - **识别释放证据**：旧 ASR 收到取消后不继续正常排空，也不作为后台任务保留；已占用的 Apple Speech 会话须完成取消，尚在启动的原生对象须结束或自行取消并确认归还，才允许新的识别会话。重用现有 cleanup/owner 接缝和 Provider 内部的会话级身份。旧文本精炼不在这道门里。
   - **故障边界**：宿主可等待的异步清理使用现有 `VoiceClock` 和单独的 2 秒等待预算，从本轮开始等待算起；超时只让当前启动报出资源未释放的可重试错误，不视为已经释放，也不另起清理任务。清理完成不自动开麦，用户可重新启动；系统同步调用不宣称可被该计时器中断。
2. Rust 帧是文本终态和唤醒的来源。宿主继续管理权限、设备、输出与 UI。收尾期间更新同轮预览但不退回录制阶段；若 Provider 在录制中无 `.final` / `.failed` 就关闭流，当前轮以可行动错误结案并释放资源；已经在收尾的流仍由当前 Rust deadline 规则裁决。检查 UI 观察者等同步回调返回后，旧轮后续操作不能覆盖新轮或发布两次。
3. 保留 macOS IMK 和 iOS 主 App 输出适配器及其发布前实时校验。失焦、目标变化、secure input、权限撤回或配置变更仍走原有拒绝/取消路径。文本精炼沿用既有超时、原文回退和云发送门；拒绝旧轮结果，不隐式写剪贴板，不向更多目标发布，不上传音频。
4. 再补不含内容的首帧诊断：区分宿主请求采音、首个非空且被接受的 PCM 段、首个 ASR preview；首次时间由原有单调时钟和当轮身份限定。使用现有诊断接缝，不储存/输出原始文本、音频、目标或凭据；不改等待/取消时限，不引入采样热路径 I/O、新线程或额外缓冲。没有首帧时只能记录未观察到，不等同于模型不可用，也不设置额外产品门禁。

## 实施与验收

- **线 1：Apple 连线**。范围 `apple/{macos,ios}`，先写有屏障的停止/重录回放，并改宿主、Provider 适配器；验证 macOS 后将相同契约接入 iOS，不统一其原生权限、生命周期或输出接口。仅在纯合约确有同义重复时复用 `apple/shared/Sources/LingxiVoiceContracts`。预计清理 macOS `VoiceHost.swift` 无归属停止任务与被替代的状态写入、以及两端确认已被取代的清理/回调逻辑；保留原文回退、输出确认和隐私门。
- **线 2：共享 Rust / FFI**。范围 `core/crates/{ai,ffi}`；先收紧 `apply_finish` 并补内核和桥接回放，再确认宿主已可依据现有帧信号接线。只用现有 C ABI 和 wire 字段；不搬平台代码，不加新依赖。每条 Cargo 命令都先过 4 GiB 内存门：本机 macOS 使用 `apple/Scripts/cargo-guarded.sh` 在项目锁内检查 `vm_stat`；若改在 Linux 执行，则逐条检查 `/proc/meminfo` 的 `MemAvailable` 并沿用串行锁。低于门槛等待下一轮，不主动清理机器。两线不重叠写文件，必要的契约变化先同步再合并。
- **验收用例**：首个 Finish 只排一个截止；重复 Finish 不刷新；同轮收尾 preview 和到期后的迟到 final；快速松键/取消/重录、清理中多次 Start 只保留最后一次；分别阻塞旧采音和 ASR 释放，并覆盖超时后不偷开、iOS 停用失败后显式重试；新轮不等旧精炼；流无终态关闭、权限撤回/焦点变化、背压/精炼失败、相同目标内仅一次写入；无隐私或中文学习回归。使用可控时钟、测试屏障、注入式 Provider、真实 FFI 回放，不靠延迟等待复现竞态。功能验证另做首字/尾字、短停顿、无 PCM 和热/冷启动样本；无真实设备数据时不报告性能达标。
- **集成**：各线独立提交，先将稳定的 Rust 契约合入隔离集成分支，再接入宿主改动；批量构建 Rust FFI、macOS 语音 suites、iOS 宿主 native-FFI suites，运行 ABI/隐私相关门与独立审查；另构建 iOS Simulator 主 App 核对平台编译和链接。实际麦克风、Fn/Globe、外部应用插入与 iOS 真机如未执行，单列。只提交隔离分支；不合入、切换或推送 `main`。

干净基线：`cargo test --locked -p ai --tests` 469 项通过，`cargo test --locked -p ffi --test voice_abi` 10 项通过；macOS 语音过滤 220 项 Swift Testing 通过、3 项现场 XCTest 跳过；iOS 宿主语音 suites 106 项通过（macOS 上链接真实 Rust FFI，不是 iOS 真机）。
