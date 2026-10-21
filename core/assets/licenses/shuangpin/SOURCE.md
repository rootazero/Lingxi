# 双拼键位表（shuangpin）

## 内容

本目录记录 `core/crates/pinyin/src/shuangpin/` 下全部键位表的来源与许可。当前有七张表，
全部登记在 `crates/pinyin/src/shuangpin/mod.rs` 的 `BUILTIN_TABLES`：

| 协议名 | 文件 / 静态量 | 显示名 | 是否用 `;` 键 |
| --- | --- | --- | --- |
| `xiaohe` | `xiaohe.rs` (`XIAOHE`) | 小鹤 | 否 |
| `ziranma` | `ziranma.rs` (`ZIRANMA`) | 自然码 | 否 |
| `microsoft` | `microsoft.rs` (`MICROSOFT`) | 微软 | 是（`ing`） |
| `sogou` | `sogou.rs` (`SOGOU`) | 搜狗 | 是（`ing`） |
| `abc` | `abc.rs` (`ABC`) | 智能ABC | 否 |
| `jiajia` | `jiajia.rs` (`JIAJIA`) | 拼音加加 | 否 |
| `ziguang` | `ziguang.rs` (`ZIGUANG`) | 紫光 | 是（`ing`） |

## 许可与实现方式

七张表都是本仓库**按公开发布的键位说明独立重写的功能事实表**（声母键、韵母键、零声母两键
三列数据 + 合法键集），**不是**从任何实现或码表文件复制、转录、转换而来：

- 未使用 GPL 代码或数据。`/Volumes/TBU4/Github/qingjian`（整体 GPL-3.0-or-later）与 Rime
  `rime-double-pinyin`（GPL-3.0-or-later）**只作为功能事实的交叉核对**：读的是「哪个键对应
  哪个韵母」这一层事实，未复制任何代码、YAML 片段、注释、命名或算法。
  `core/assets/licenses/rime-ice/`（GPL-3.0-only，2026-10-22 P4 已移除；大而全词源换成 `core/assets/licenses/rime-wanxiang/`）与本目录
  无关。
- 表内只包含「键位 → 拼音」这一层不可版权化的功能事实；解码、编码、合法键检查全部由
  `shuangpin/scheme.rs` 的共享实现完成，各表文件不含按方案分支的输入逻辑。
- 每张表的「键位与公开表一致」断言写在对应模块的 `keymap_matches_published_table` 测试里，
  键位变更会直接失败，而不是悄悄漂移。

## 逐方案核验来源

每个方案的 URL、许可、与其它来源的冲突都同时记录在对应源文件顶部的模块文档里。

### 小鹤（`xiaohe`）

- 官方站点键位图：<https://flypy.cc/>——`v = zh`、`i = ch`、`u = sh`。
- 官方入门文档零声母规则（<https://flypy.cc/help/>，镜像
  <https://www.kancloud.cn/flypy/xhrm/3245086>）。
- 第三方逐键文字表交叉核对：<https://laidazi.com/shuangpin/xiaohe-introduce>。
- 由此 `uu = shu`、`ru = ru`、`fa = fa`，即 `uurufa → shurufa`。

### 自然码（`ziranma`）

- 中文维基百科「双拼」<https://zh.wikipedia.org/wiki/双拼>（CC BY-SA，仅作事实核对）：自然码
  `q=iu, w=ia/ua, r=uan, t=ue/ve, y=uai/ing, o=uo/o, p=un, s=ong/iong, d=iang/uang, k=ao,
  l=ai, z=ei, x=ie, c=iao, v=ui/ü, b=ou, n=in, m=ian`。
- 核对来源：Rime `double_pinyin.schema.yaml`（<https://github.com/rime/rime-double-pinyin>，
  GPL-3.0-or-later）与 `/Volumes/TBU4/Github/qingjian`（GPL-3.0-or-later），两者与上表逐键
  一致。
- 冲突记录：InputKing 文档 <https://inputking.com/chinese/document.php> 把自然码零声母描述为
  「用字母 `e` 作声码」，与本仓库采用的「双写首字母 / 直接写」口径不同（`aa = a`、`ah = ang`、
  `eg = eng`）。本表取维基 + Rime 的一致口径，`decode_pair` 仍接受 InputKing 式写法里
  合法的部分（例如 `ee = e` 在两种口径下一致）。

### 微软（`microsoft`）

- InputKing 文档 <https://inputking.com/chinese/document.php>「双拼 (微软拼音)」键位图：
  `q=iu, w=ia/ua, r=uan, t=ue, y=uai/ü, u=sh, i=ch, o=o/uo, p=un, a=a, s=ong/iong,
  d=iang/uang, f=en, g=eng, h=ang, j=an, k=ao, l=ai, ;=ing, z=ei, x=ie, c=iao,
  v=zh/ui/ü/ve, b=ou, n=in, m=ian`，零声母以 `o` 起头。
- 核对来源：Rime `double_pinyin_mspy.schema.yaml`（GPL-3.0-or-later），逐键一致。
- 零声母同时登记了「`o` 前缀」主写法与 `aa / al / aj / ah / ak / ee / ez / ef / eg / er / ou`
  兼容写法；`encode` 取第一条（`o` 前缀），`decode_pair` 两种都认。
- 搜狗的区别见下条（`v` 键）。

### 搜狗（`sogou`）

- 与微软的唯一差别：`v` 键只有 `ui`（Rime `double_pinyin.schema.yaml` 中的
  `derive/T$/V/` 一行把微软的 `ve` 从 `v` 挪走），因此微软 `lv = lve` 而搜狗 `lv` 不成音节，
  搜狗 `lve` 用 `lt`。
- 其余键位（含 `;=ing`、`y=uai/ü`、`t=ue`）与微软相同，故两表共用零声母写法。
- 核对来源：Rime `double_pinyin.schema.yaml` + InputKing 搜狗/微软表述。

### 智能ABC（`abc`）

- InputKing 文档「双拼 (智能ABC)」：`a=zh, e=ch, v=sh`（声母），韵母 `q=ei, w=ian, r=iu,
  t=iang/uang, y=ing, o=uo/o, p=uan, s=iong/ong, d=ia/ua, f=en, g=eng, h=ang, j=an, k=ao,
  l=ai, z=iao, x=ie, c=in/uai, v=ü, b=ou, n=un, m=ui/ve/ue`，零声母以 `o` 作声码。
- 核对来源：Rime `double_pinyin_abc.schema.yaml`（GPL-3.0-or-later）的
  `zh→A, ch→E, sh→V, er|iu→R, i?ong→S, in|uai→C, [uv]e|ui→M` 与零声母 `^[aoe].* → O`。
- 冲突记录：InputKing 的图把 `r` 写作 `er`，但 ABC 的零声母 `er` 实际记作 `or`（`o` 声码 +
  `r` 键），故本表 `r` 只留 `iu`，`er` 放在零声母表；两处指向同一键位事实。

### 拼音加加（`jiajia`）

- Rime `double_pinyin_pyjj.schema.yaml`（GPL-3.0-or-later）：`zh→V, ch→U, sh→I, [iu]a→B,
  uan→C, ao→D, iang|uang→H, ian→J, iao→K, in→L, ie→M, iu→N, uo→O, ou→P, er|ing→Q, en→R,
  ai→S, eng→T, ui|v→V, ei→W, [uv]e|uai→X, i?ong→Y, un→Z`，零声母 `^([ae])(.*)$ → $1$1$2`，
  另有 `^o(.*)$ → $1` 兼容写法。
- 核对来源：fcitx5 `libime` 的 pyjj 表与 `/Volumes/TBU4/Github/qingjian`（GPL-3.0-or-later），
  三者与本表逐键一致。
- 冲突记录：InputKing 的「双拼 (拼音加加方案1)」表与同页「中文之星」表完全相同
  （`q=er/ing, w=ei, r=en, u=ch, i=sh, v=zh/ui/ü, x=uai/ue, z=un`），与本表不同。「方案1」只是
  加加的若干候选键位之一，且同页两表重复更像是录入错误；本表取 Rime / libime / 青简三方
  一致的那一版，并保留 `o` 前缀兼容写法。
- 反直觉但三方一致：`en` 写作 `er`，`er` 写作 `eq`（由零声母双写规则推导得出）。

### 紫光（`ziguang`）

- InputKing 文档「双拼 (紫光拼音)」：`u=zh, a=ch, i=sh`（声母），`q=ao, w=en, r=an, t=eng,
  y=in/uai, o=uo/o, p=ai, s=ang, d=ie, f=ian, g=iang/uang, h=iong/ong, j=er/iu, k=ei,
  l=uan, ;=ing, z=ou, x=ia/ua, v=ü, b=iao, n=ve/ue/ui, m=un`，零声母以 `o` 作声码。
- 核对来源：第三方键位说明 <https://www.peterjxl.com/typewriting/Double-spelling-option> 与
  <https://developer.cloud.tencent.com/news/502996>（`üe` 在 `n`、`ing` 在分号键），以及
  `/Volumes/TBU4/Github/qingjian`（GPL-3.0-or-later），逐键一致。
- 说明：Rime 没有紫光方案文件（`double_pinyin_ziguang.schema.yaml` 不存在，404），故紫光
  的交叉核对只有上述三处。

## 未纳入 / 标记待核实的方案

- **国标双拼**：GB/T 34947-2017《信息技术 汉语拼音双拼和三拼输入通用要求》目前仅由次级来源
  确认标准名称，**权威完整键位表尚未核实**；网上流传的「国标」表与标准口径不一，因此核实前
  不建表、不加枚举。不做猜测映射，也不把国标列为 non-goal——它是**尚未验证**项。
- **首道、小浪**等方案：来源与版本未核实，故**尚未纳入**（不是排除，也不是已支持）。
- 其余小众方案（如新华、蓝天、超强、智能狂拼等）**尚未验证 / 未纳入**本阶段范围。

## 已知局限

- **`lo` 与 `luo` 共用键位**：所有方案的 `o` 键同时承载 `uo`，`luo` 优先，于是 `lo` 的键对
  总解成 `luo`。`tests/shuangpin_schemes.rs` 用 `SHARED_KEY_PAIRS` 显式承认这一个冲突，
  并对每个方案断言冲突集合恰为此一条，不静默跳过、也不随便挑一个音节。
- **`;` 键已贯通到 engine / FFI / Swift**：微软 / 搜狗 / 紫光的 `ing` 在 `;` 上（明 = `m;`）。
  本 crate 通过 `Scheme::is_legal_key` / `Scheme::uses_semicolon` / `DoublePinyinScheme::uses_semicolon`
  声明键位；engine 侧由 `Engine::can_accept_input_key()` 仅在 `;` 构成合法第二键解码对时放行，
  单键 `;` 永不成音节（`decode_single(';') == None`），`;;` 同样不成音节；显示拼音不参与上屏，
  Enter 仍上屏原始组合键，并有回归测试（`core/crates/engine/tests/shuangpin_input.rs`）。
  此前「分号只是库内合法键位、宿主接线未做」的表述已过时。
- 单键 `;` 永远不是音节（`decode_single(';') == None`），不会被静默吞进某个音节；`;;` 同样
  不成音节。

## 显示拼音不参与上屏

`InputScheme::display_pinyin`（及 `Engine::display_pinyin`）只把原始按键解码成显示用拼音；
上屏路径（`Engine::enter`、选词）始终使用原始组合键。例如小鹤输入 `uurufa` 显示 `shurufa`，
确认（Enter）上屏的仍是 `uurufa`。非法的键对与落单的键在显示里原样保留，不猜测补全。
