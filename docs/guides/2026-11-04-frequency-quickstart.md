# 灵犀词频优化快速启动指南

**如果您将来需要再次优化词频，按照本指南快速上手。**

---

## 快速参考

### 文档位置
- **完整用户指南**：`docs/guides/2026-11-04-frequency-optimization-summary.md`
- **技术报告**：`/tmp/lingxi-L1L2-final-summary.md`
- **数据分析**：`/tmp/final_report.md`

### 关键代码位置

| 修改内容 | 文件 | 行号 |
|---------|------|------|
| L1 参数（kappa）| `core/tools/lx-build/src/commands/pack.rs` | 55 |
| L1 参数（ambiguous_min_count）| `core/tools/lx-build/src/commands/pack.rs` | 64 |
| L2 排序算法 | `core/tools/lx-build/src/score.rs` | 162-172 |
| 回归测试 | `core/crates/ffi/tests/real_resources.rs` | - |
| 构建脚本 | `apple/macos/Scripts/build-input-method.sh` | - |

### 关键 Git 提交

```
de91e2af - feat(dict): compress frequency range via logarithmic sorting
d3e89fea - feat(dict): optimize frequency parameters based on rime-wanxiang analysis
6007c139 - test(ffi): add high-frequency word ranking regression test
```

---

## 场景 1：调整参数（最常见）

**目标**：改进某些词的排序效果

### 快速流程

```bash
# 1. 修改参数
vim core/tools/lx-build/src/commands/pack.rs

# 2. 找到这两行，根据需要调整：
# - kappa（当前：100.0）
# - ambiguous_min_count（当前：150）

# 3. 验证编译
cargo check -p lx-build

# 4. 重建词库
cd core && make base

# 5. 安装测试
cp core/data/out/base.lx ~/Library/Input\ Methods/Lingxi.app/Contents/Resources/
killall -9 LingxiHost 2>/dev/null
sleep 2

# 6. 验证效果
# 在任意文本编辑器中测试高频词输入
```

### 调整建议

| 问题 | 解决方案 | 参数调整 |
|------|---------|---------|
| 低频专业词缺失 | 增加保护 | ↑ kappa |
| 垃圾词混入 | 减少噪声 | ↓ kappa |
| 多音词污染 | 提高门槛 | ↑ ambiguous_min_count |
| 多音词缺失 | 放宽门槛 | ↓ ambiguous_min_count |

**建议调整幅度**：每次 ±30%（如 kappa: 100 → 70 或 100 → 130）

---

## 场景 2：修改排序算法（高级）

**目标**：改变词条的排序方式（如改用对数、平方根等）

### 文件位置

`core/tools/lx-build/src/score.rs` 中的 `prune` 函数（第 162-172 行）

### 当前实现（对数排序）

```rust
let by_logp_eff = |a: &Effective, b: &Effective| {
    let a_logp = a.c_eff.ln();
    let b_logp = b.c_eff.ln();
    b_logp.total_cmp(&a_logp)
        .then(a.entry.text.cmp(&b.entry.text))
};
basic.sort_by(by_logp_eff);
category.sort_by(by_logp_eff);
rest.sort_by(by_logp_eff);
```

### 其他排序方案

**方案 1：平方根压缩**
```rust
let by_sqrt_eff = |a: &Effective, b: &Effective| {
    let a_sqrt = a.c_eff.sqrt();
    let b_sqrt = b.c_eff.sqrt();
    b_sqrt.total_cmp(&a_sqrt)
        .then(a.entry.text.cmp(&b.entry.text))
};
```

**方案 2：幂次压缩（0 < n < 1）**
```rust
let n = 0.5;  // 调整此值：0 = 完全压缩，1 = 无压缩
let by_power_eff = |a: &Effective, b: &Effective| {
    let a_pow = a.c_eff.powf(n);
    let b_pow = b.c_eff.powf(n);
    b_pow.total_cmp(&a_pow)
        .then(a.entry.text.cmp(&b.entry.text))
};
```

**方案 3：Sigmoid 压缩（S 形曲线）**
```rust
let sigmoid = |x: f64| 1.0 / (1.0 + (-x / 100000.0).exp());
let by_sigmoid_eff = |a: &Effective, b: &Effective| {
    let a_sig = sigmoid(a.c_eff);
    let b_sig = sigmoid(b.c_eff);
    b_sig.total_cmp(&a_sig)
        .then(a.entry.text.cmp(&b.entry.text))
};
```

### 修改流程

```bash
# 1. 修改 score.rs 的 by_logp_eff 定义（或创建新的比较器）
vim core/tools/lx-build/src/score.rs

# 2. 验证编译
cargo check -p lx-build

# 3. 如果使用新比较器，修改调用点
# 查找：basic.sort_by(by_logp_eff);
# 改为：basic.sort_by(by_xxx_eff);

# 4. 重新检查编译
cargo check -p lx-build

# 5. 重建和测试（同场景 1）
cd core && make base
```

---

## 场景 3：添加新的验证测试

**目标**：测试新的关键词对排序是否正确

### 文件位置

`core/crates/ffi/tests/real_resources.rs` 中的 `high_frequency_words_rank_correctly_with_full_dictionary` 函数

### 添加新的测试用例

```rust
#[test]
fn high_frequency_words_rank_correctly_with_full_dictionary() {
    // ... 已有的设置代码 ...

    // 添加新的验证（示例：验证"有个"比"有股"排序靠前）
    assert!(
        candidates.iter().position(|c| c.text == "有个").unwrap_or(999) <
        candidates.iter().position(|c| c.text == "有股").unwrap_or(999),
        "有个 should rank before 有股"
    );

    // 或者更简单的验证（只检查是否在前 9 个候选）
    assert!(
        candidates_contain(&candidates, "有个"),
        "有个 should be in top candidates"
    );
}
```

### 运行测试

```bash
cargo test -p ffi --test real_resources high_frequency_words_rank_correctly -- --nocapture
```

---

## 场景 4：对比不同参数版本的词库

**目标**：比较两个不同参数构建出来的词库效果

### 快速对比方法

```bash
# 1. 构建版本 A
# （修改参数后执行）
cd core && make base
cp core/data/out/base.lx ~/Desktop/base-v-a.lx

# 2. 构建版本 B
# （修改参数后执行）
cd core && make base
cp core/data/out/base.lx ~/Desktop/base-v-b.lx

# 3. 比较文件大小
ls -lh ~/Desktop/base-v-*.lx

# 4. 比较文件哈希
shasum -a 256 ~/Desktop/base-v-*.lx

# 5. 二进制差异分析
cmp -l ~/Desktop/base-v-a.lx ~/Desktop/base-v-b.lx | head -20
```

### 性能对比

```bash
# 1. 构建时间（自动）
time make base

# 2. 词库统计（需要自定义脚本，当前未实现）
# lx-build 可能支持 --stats 标志，待确认
```

---

## 场景 5：完整的 A/B 扫描测试

**目标**：系统地测试多个参数组合

### 使用参数扫描框架

Worker 任务已创建参数扫描框架，位置：
```
/Volumes/TBU/Workspace/.worktrees/freqopt-params
  └── core/tools/lx-build/tests/benchmark_frequency_params.rs
```

### 快速启动

```bash
# 1. 切换到 worktree
cd /Volumes/TBU/Workspace/.worktrees/freqopt-params

# 2. 查看测试框架
cat core/tools/lx-build/tests/benchmark_frequency_params.rs

# 3. 运行参数扫描
cargo test -p lx-build --test benchmark_frequency_params -- --nocapture

# 4. 分析输出结果
# （输出应显示不同参数组合的性能对比）
```

### 修改测试参数

编辑 `benchmark_frequency_params.rs` 中的参数数组：
```rust
let kappa_values = vec![50.0, 75.0, 100.0, 125.0, 150.0];
let ambiguous_min_count_values = vec![100, 150, 200, 250, 300];
```

---

## 场景 6：紧急回滚

**目标**：快速恢复到之前的词库版本

### 方法 1：使用备份

```bash
# 列出备份
ls -lh ~/Desktop/base.lx.backup*

# 恢复备份
cp ~/Desktop/base.lx.backup-L1-kappa100 \
   ~/Library/Input\ Methods/Lingxi.app/Contents/Resources/base.lx

killall -9 LingxiHost 2>/dev/null
sleep 2
```

### 方法 2：使用 Git 回滚

```bash
# 查看提交历史
git log --oneline -10

# 回滚到某个提交
git checkout <commit-hash> -- core/tools/lx-build/src/commands/pack.rs
git checkout <commit-hash> -- core/tools/lx-build/src/score.rs

# 重新构建
cargo check -p lx-build
cd core && make base

# 安装
cp core/data/out/base.lx ~/Library/Input\ Methods/Lingxi.app/Contents/Resources/
```

### 方法 3：使用原始轻量词库

```bash
# seed.lx 仍然存在（为回退预留）
cp ~/Library/Input\ Methods/Lingxi.app/Contents/Resources/seed.lx \
   ~/Library/Input\ Methods/Lingxi.app/Contents/Resources/base.lx

killall -9 LingxiHost 2>/dev/null
```

---

## 故障排查速查表

| 问题 | 症状 | 解决方案 |
|------|------|---------|
| 词库未生效 | 输入行为无变化 | 确认词库大小 > 40M；重启进程 |
| 构建失败 | `make base` 报错 | 确认在 `core/` 目录；检查 Rust 环境 |
| 测试失败 | `cargo test` 失败 | 检查词库路径；确认参数调整有效 |
| 性能下降 | 输入延迟增加 | 检查词库大小；考虑回滚参数 |
| 编译错误 | 语法错误 | 运行 `cargo check -p lx-build` 查看详细 |

---

## 数据驱动的参数选择

### 基于 rime-wanxiang 的参数建议

**统计基础**（1,337,975 词条）：
- P50（中位数）= 333
- P75 = 816
- P90 = 2,674
- P95 = 6,200
- P99 = 27,800

**参数推荐**（基于这个分布）：

| P50 的百分比 | kappa 值 | 特点 |
|------------|---------|------|
| 10% | 33 | 低频词保护弱，垃圾词易混入 |
| 20% | 67 | 低频词保护中等 |
| **30%** | **100** | **平衡点（当前）** |
| 40% | 133 | 低频词保护强，可能过度 |
| 50% | 167 | 接近 P50 本身，可能导致中频词过度保护 |

---

## 性能基准参考

**构建耗时**（参考值）：
- 基准（seed.lx）：< 1 分钟
- **L1 参数调优（base.lx）：4-5 分钟**
- L2 对数排序：4-5 分钟（与 L1 相同）

**词库大小**（预期范围）：
- seed.lx：6-7 MB
- **base.lx：50-52 MB**
- domain.lx：36-38 MB

**内存占用**（运行时）：
- LingxiHost 进程：80-150 MB
- （取决于 Rime/词库加载）

---

## 下次优化的建议清单

- [ ] 从 rime-wanxiang 更新语料数据（每 3-6 个月）
- [ ] 重新分析词频分布统计（P50、P75、P90 等）
- [ ] 根据用户反馈调整参数（哪些词排序不理想？）
- [ ] 考虑 L3 优化（扩展词库容量）
- [ ] 考虑 L4 优化（多音字权重）
- [ ] 更新文档（记录新的参数值和调整原因）

---

## 联系与反馈

- **问题排查**：查看完整用户指南 `docs/guides/2026-11-04-frequency-optimization-summary.md`
- **深入理解**：查看技术报告 `/tmp/lingxi-L1L2-final-summary.md`
- **数据参考**：查看数据分析 `/tmp/final_report.md`

---

**最后更新**：2026-11-04  
**版本**：1.0
