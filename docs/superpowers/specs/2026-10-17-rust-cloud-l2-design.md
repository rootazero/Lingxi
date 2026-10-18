# Rust Cloud L2 重构设计

> **〔2026-10-18 整体失效声明（Task 0 文档同步）〕** 本文**整体历史失效，不得实施**。权威文本为 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，下称「1018 spec」），清单见其 §16。
>
> - 其中把网络请求、Provider、worker/thread、tokio/reqwest、缓存或 API key 放进 Rust 的架构，违反根 `CLAUDE.md` 与 `core/CLAUDE.md` 的 Rust 边界（不联网 / 不持有密钥 / 不起线程）及 1018 spec 的职责划分；不得作为捷径或重构依据。
> - 其 L2 rank/continuation 类型也不再是本产品契约；仅可把 Provider 输出有界性、错误分类或迁移风险的观察当作历史背景。
> - 本文历史文字保留，仅作失效记录。

## 动机

当前架构将网络请求放在 Swift 端，导致：
1. 复杂的 FFI 边界：每个请求都要跨越 Rust→Swift 边界
2. 状态同步问题：配置、consent、policy 在多处同步
3. 调试困难：8 层门禁嵌套，难以追踪问题
4. 不符合跨平台目标：Swift 代码无法复用到 Windows/Linux

参考 qingjian 的成功经验，将网络请求移到 Rust 端。

## 目标架构

```
┌─────────────────────────────────────────┐
│ Swift/Platform Layer (macOS/iOS/...)   │
│ - UI 展示                               │
│ - 配置读写（UserDefaults/Keychain）    │
│ - IMK/UIKit 事件处理                    │
└─────────────────┬───────────────────────┘
                  │ FFI (简化)
                  │ - 配置传入
                  │ - 结果回调
┌─────────────────┴───────────────────────┐
│ Rust Core                               │
│ - Engine (已有)                         │
│ - Cloud L2 Provider (新增)              │
│   - 网络请求 (reqwest)                  │
│   - 防抖 (tokio::time)                  │
│   - 缓存                                │
│   - 独立线程                            │
└─────────────────────────────────────────┘
```

## 新增 Rust Crate: `cloud`

### 位置
`core/crates/cloud/`

### 依赖
```toml
[dependencies]
reqwest = { version = "0.12", features = ["json"] }
tokio = { version = "1", features = ["rt", "sync", "time"] }
serde = { version = "1", features = ["derive"] }
serde_json = "1"
```

### 核心类型

```rust
/// Cloud L2 配置
#[derive(Clone)]
pub struct CloudConfig {
    pub enabled: bool,
    pub endpoint: String,
    pub model: String,
    pub api_key: String,
}

/// 排序请求
pub struct RankRequest {
    pub sequence: u64,
    pub keys: String,
    pub candidates: Vec<String>,
    pub context: String,
}

/// 排序结果
pub struct RankResult {
    pub sequence: u64,
    pub rank: Option<Vec<u32>>,
    pub corrections: Vec<Correction>,
}

/// 续写请求
pub struct ContinuationRequest {
    pub sequence: u64,
    pub anchor: String,
    pub context: String,
}

/// 续写结果
pub struct ContinuationResult {
    pub sequence: u64,
    pub text: String,
}

/// Cloud Provider
pub struct CloudProvider {
    config: CloudConfig,
    request_tx: mpsc::Sender<Request>,
    result_rx: mpsc::Receiver<Result>,
}

impl CloudProvider {
    pub fn new(config: CloudConfig) -> Self {
        // 启动后台线程
        let (request_tx, request_rx) = mpsc::channel();
        let (result_tx, result_rx) = mpsc::channel();
        
        let worker = Worker::new(request_rx, result_tx, config.clone());
        std::thread::spawn(move || worker.run());
        
        Self { config, request_tx, result_rx }
    }
    
    pub fn submit_rank(&self, request: RankRequest) {
        let _ = self.request_tx.send(Request::Rank(request));
    }
    
    pub fn submit_continuation(&self, request: ContinuationRequest) {
        let _ = self.request_tx.send(Request::Continuation(request));
    }
    
    pub fn poll_result(&self) -> Option<Response> {
        self.result_rx.try_recv().ok()
    }
}
```

### Worker (后台线程)

```rust
struct Worker {
    request_rx: mpsc::Receiver<Request>,
    result_tx: mpsc::Sender<Response>,
    client: reqwest::Client,
    config: CloudConfig,
    debounce: Duration,
    cache: LruCache<CacheKey, CacheValue>,
}

impl Worker {
    fn run(mut self) {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        
        while let Ok(first) = self.request_rx.recv() {
            // 防抖：在窗口内只保留最后一个请求
            let request = self.debounce(first);
            
            // 检查缓存
            let key = CacheKey::from(&request);
            if let Some(cached) = self.cache.get(&key) {
                self.result_tx.send(cached.clone()).ok();
                continue;
            }
            
            // 发送网络请求
            match runtime.block_on(self.send_request(&request)) {
                Ok(response) => {
                    self.cache.put(key, response.clone());
                    self.result_tx.send(response).ok();
                }
                Err(err) => {
                    eprintln!("Cloud request failed: {}", err);
                }
            }
        }
    }
    
    fn debounce(&self, mut latest: Request) -> Request {
        loop {
            match self.request_rx.recv_timeout(self.debounce) {
                Ok(newer) => latest = newer,
                Err(RecvTimeoutError::Timeout) => return latest,
                Err(RecvTimeoutError::Disconnected) => return latest,
            }
        }
    }
    
    async fn send_request(&self, request: &Request) -> Result<Response> {
        // 构造 HTTP 请求
        let url = format!("{}/chat/completions", self.config.endpoint);
        let body = self.build_request_body(request)?;
        
        let response = self.client
            .post(&url)
            .header("Authorization", format!("Bearer {}", self.config.api_key))
            .json(&body)
            .send()
            .await?;
        
        let json: serde_json::Value = response.json().await?;
        self.parse_response(request, json)
    }
}
```

## FFI 集成

### Engine 侧

在 `engine` crate 中添加：

```rust
pub struct Engine {
    // ... 现有字段
    cloud_provider: Option<Box<dyn CloudProvider>>,
}

impl Engine {
    pub fn set_cloud_provider(&mut self, provider: Box<dyn CloudProvider>) {
        self.cloud_provider = Some(provider);
    }
    
    fn maybe_submit_cloud_rank(&mut self) {
        if let Some(provider) = &self.cloud_provider {
            let request = RankRequest {
                sequence: self.generation,
                keys: self.current_keys(),
                candidates: self.current_candidates(),
                context: self.current_context(),
            };
            provider.submit_rank(request);
        }
    }
    
    pub fn poll_cloud_results(&mut self) {
        if let Some(provider) = &self.cloud_provider {
            while let Some(result) = provider.poll_result() {
                // 检查 generation
                if result.sequence != self.generation {
                    continue;
                }
                // 应用结果
                self.apply_cloud_result(result);
            }
        }
    }
}
```

### FFI 层

```rust
// ffi/src/cloud.rs

#[repr(C)]
pub struct CloudConfigFFI {
    pub enabled: bool,
    pub endpoint: *const c_char,
    pub model: *const c_char,
    pub api_key: *const c_char,
}

#[no_mangle]
pub extern "C" fn lingxi_engine_set_cloud_config(
    engine: *mut Engine,
    config: *const CloudConfigFFI,
) {
    let engine = unsafe { &mut *engine };
    let config = unsafe { &*config };
    
    if !config.enabled {
        engine.set_cloud_provider(None);
        return;
    }
    
    let cloud_config = CloudConfig {
        enabled: config.enabled,
        endpoint: unsafe { CStr::from_ptr(config.endpoint).to_string_lossy().into_owned() },
        model: unsafe { CStr::from_ptr(config.model).to_string_lossy().into_owned() },
        api_key: unsafe { CStr::from_ptr(config.api_key).to_string_lossy().into_owned() },
    };
    
    let provider = CloudProvider::new(cloud_config);
    engine.set_cloud_provider(Box::new(provider));
}
```

### Swift 侧

```swift
// 简化为只读取配置并传给 Rust
func updateCloudConfig() {
    let settings = loadCloudSettings()
    let apiKey = loadAPIKey()
    
    guard settings.aiEnabled && settings.mode == .cloud else {
        // 禁用 Cloud
        var config = CloudConfigFFI(enabled: false, ...)
        lingxi_engine_set_cloud_config(engine, &config)
        return
    }
    
    var config = CloudConfigFFI(
        enabled: true,
        endpoint: settings.endpoint.cString,
        model: settings.model.cString,
        api_key: apiKey.cString
    )
    lingxi_engine_set_cloud_config(engine, &config)
}
```

## 删除的 Swift 代码

1. `CloudL2DirectProvider.swift` - 完全删除
2. `CloudL2DirectTransport.swift` - 完全删除
3. `CloudL2DirectGatekeeper.swift` - 完全删除
4. `CloudL2DirectCodec.swift` - 部分移到 Rust
5. `TrackBCoordinator+CloudL2.swift` - 大幅简化
6. `InputController+CloudL2.swift` - 只保留配置读写

## 保留的 Swift 代码

1. **配置读写**：`L2SettingsStore`, `CloudAISettingsStore`
2. **UI**：偏好设置面板
3. **权限提示**：授权弹窗（如果需要）

## 迁移步骤

### Phase 1: 创建 Rust Cloud Crate
- [ ] 创建 `core/crates/cloud/`
- [ ] 实现 `CloudProvider` 和 `Worker`
- [ ] 添加单元测试
- [ ] 模拟网络请求测试

### Phase 2: 集成到 Engine
- [ ] 在 `engine` 中添加 `CloudProvider` trait
- [ ] 实现 `submit_rank` 和 `poll_result`
- [ ] 更新 composition 逻辑调用 cloud

### Phase 3: FFI 绑定
- [ ] 添加 `cloud.rs` 到 FFI
- [ ] 导出配置接口
- [ ] 导出结果回调

### Phase 4: Swift 简化
- [ ] 删除 Provider/Transport/Gatekeeper
- [ ] 简化 InputController，只读取配置
- [ ] 调用 FFI 传递配置
- [ ] 处理结果回调

### Phase 5: 测试验证
- [ ] 单元测试
- [ ] 集成测试
- [ ] 手动测试 AI 功能
- [ ] 性能对比

## 优势

1. **简单**：没有复杂的门禁和状态同步
2. **可靠**：防抖和缓存在 Rust 端，不受 Swift 生命周期影响
3. **跨平台**：网络逻辑完全可复用
4. **可测试**：Rust 端易于单元测试
5. **可维护**：单一真相来源，没有 FFI 边界的状态不一致

## 风险

1. **Rust 网络库**：需要 `reqwest` 和 `tokio`，增加编译时间
2. **FFI 复杂度**：配置传递需要正确的内存管理
3. **调试**：跨 Rust/Swift 边界的调试相对困难

## 替代方案

如果不想添加 tokio runtime，可以：
1. 使用 `ureq`（同步 HTTP 客户端）
2. 使用 `std::thread` + `std::sync::mpsc`
3. 手动管理连接池

## 下一步

1. 创建 `cloud` crate
2. 实现基本的 HTTP 请求
3. 集成到 engine
4. 简化 Swift 端

## 参考

- qingjian: `/Volumes/TBU4/Github/qingjian/crates/qingjian-predict/`
- rime: 类似架构，但 C++ 实现
