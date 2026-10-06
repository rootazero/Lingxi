# Lingxi FFI 设计规格：语音输入二期基础边界

> 2026-10-06 修订（单仓库迁移）：当前路径与 crate 名统一为 `core/` workspace 和短名；Rust 命令默认先从仓库根 `cd core`。算法 / API、原始提交与测量身份不变，历史文档文件名保留。

- 状态：设计稿，待用户审阅
- 日期：2026-10-04
- 范围：`core/` Rust/C ABI

## 1. 目标与非目标

本规格定义 Rust 核心与 Swift 宿主之间唯一的粗粒度 C ABI，使现有 `engine` 能被薄宿主调用，并为后续 `ai` 的语音文本事件、Provider 请求和结果回送提供稳定边界。

不在本规格实现或定义：音频采集、PCM、VAD、ASR 模型、网络、Apple 类型、Swift UI、Rust 线程、Rust 定时器或异步运行时。Rust 不接收原始音频；语音只以识别后的结构化文本事件进入 ABI。

## 2. 所有权与调用模型

`lx_host` 是 opaque handle。创建、处理、回送、维护和销毁必须由宿主的同一串行执行上下文调用；ABI 不提供内部锁，也不承诺并发安全。Swift 在 `destroy` 前停止 Provider/timer，并使旧回调失效。

调用期间 ABI 只读宿主传入的字节；Rust 需要保存的内容立即复制。返回 `lx_frame` 只在下一次同一 handle 调用前有效；宿主若需跨调用保存，必须复制字节。ABI 不向宿主暴露 `Vec`、`String`、trait object 或 Rust 内部引用。

所有公开结构使用固定宽度整数、显式 tag 和显式 size；禁止 C `bool`、`long` 和隐式布局依赖。未知 tag、尺寸不匹配、整数溢出、`NULL + nonzero len`、非法 UTF-8 必须返回结构化错误，不得 panic 或部分修改状态。

## 3. 生命周期 API

概念 API：

```c
lx_host_create(config, callbacks, &host)
lx_host_process(host, event, &frame)
lx_host_deliver(host, result, &frame)
lx_host_persist(host)
lx_host_maintain(host, now_ms, &frame)
lx_host_destroy(host)
```

`process` 处理键盘、语音、剪贴板、取消和 timer 事件；`deliver` 处理 Provider 结果。Rust 不回调 Swift 执行异步任务；若返回帧中有 Provider request，宿主负责执行并再次调用 `deliver`。

`persist` 和 `maintain` 延续现有宿主驱动原则：Rust 不读时钟、不起线程、不自行落盘 timer。

## 4. 字节与事件

```c
typedef struct {
    const uint8_t *ptr;
    size_t len;
} lx_bytes;

typedef struct {
    uint32_t kind;
    uint32_t size;
    uint64_t now_ms;
} lx_event_header;
```

`ptr == NULL && len == 0` 表示空字节；非空内容必须是有效 UTF-8（除非字段明确声明为不透明 bytes）。所有事件的 `now_ms` 为宿主注入的单调逻辑时间，Scheduler 只用它推进状态。

事件类型至少包括 `KEY`、`VOICE`、`TIMER_FIRED`、`CLIPBOARD`、`CANCEL`。语音事件字段：

```c
typedef struct {
    uint64_t session_id;
    uint64_t sequence;
    uint32_t phase;       /* started/partial/committed/final/cancelled/failed */
    uint32_t flags;
    float confidence;
    uint64_t audio_start_ms;
    uint64_t audio_end_ms;
    lx_bytes text;
    lx_bytes error_code;
} lx_voice_event;
```

`session_id` 由宿主生成；`sequence` 只保证同一 session 内排序；Rust 自己管理 `generation`。audio 时间轴是元数据，不表示 Rust 接收音频。

## 5. Frame 快照

Rust 内部 `Frame` 不直接作为 ABI 类型。ABI frame 是调用期间有效的快照：

```c
typedef struct {
    uint64_t generation;
    uint64_t session_id;
    uint32_t flags;
    uint32_t item_count;
    lx_bytes preedit;
    lx_bytes commit;
    const lx_frame_item *items;
    lx_error_info error;
} lx_frame;
```

候选/结果项携带来源、标志、可选 id、文本和 score。`STATIC` 只表示来源来自 mmap 静态词库，`OWNED` 表示 Rust 生成或复制的文本；二者都由 Rust 管理，宿主不得释放。用户词不得伪装成静态词。第一版统一返回可读 UTF-8 字节，不提前暴露 mmap 基址。

## 6. Provider request/result

Frame 可带一个或多个待执行 request；request 含 `request_id`、`generation`、track、provider kind 和不透明 payload。宿主执行 Provider 后传入 `request_id + generation + result`。Rust 必须验证 request 存在、generation 当前、事务未取消、payload 合法和 provider 类型匹配；否则返回 `STALE_RESULT` 或 `INVALID_ARGUMENT`，不产生状态副作用。

Provider 无法真正取消不影响语义取消：逻辑 request 先标记失效，迟到结果直接丢弃。

## 7. 错误与安全

ABI status 至少包括 `OK`、`INVALID_ARGUMENT`、`INVALID_UTF8`、`INVALID_EVENT`、`STALE_RESULT`、`NOT_FOUND`、`BACKPRESSURE`、`TRANSACTION_REJECTED`、`INTERNAL`。Frame 可附带 stage、code、recoverable、user_visible 和非敏感 detail。

FFI 边界必须 containment panic；不得让 Rust panic 穿过 C ABI。错误 detail 不包含 PCM、完整宿主文档、完整上下文或云端原始响应。

## 8. 验收测试

必须覆盖：创建/处理/销毁；空和非法 UTF-8；空指针长度组合；长度溢出；frame 生命周期；宿主复制后的稳定性；静态/用户/Owned 来源区分；旧、重复、未知和已取消 request 的 `deliver`；销毁顺序；panic containment；`persist`/`maintain`；调用模型约束。测试必须证明 FFI 不改变 L1 在无 AI/无 Provider 时的行为。

## 9. 后续裁决

实现前须在公开 API 评审中固定：完整 tag 数值、版本字段与 ABI 兼容策略、frame item 的完整布局、request payload 编码、callbacks 是否保留、错误 code 表和 cbindgen 生成流程。上述项目不是实现阶段的隐式决定，必须进入正式 API 评审记录。
