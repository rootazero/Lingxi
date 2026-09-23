AI 输入法不是消灭输入引擎，而是把 AI 从“词库外挂”提升成整个输入决策链的上层控制器。

也就是说，传统输入法的“解析—候选—提交”不能丢；真正要改的是它的地位。未来的结构应该是：

用户意图
   ↓
多模态输入
 ┌──────┬──────┬──────┐
 │键盘  │语音  │上下文│
 └──────┴──────┴──────┘
          ↓
     Intent Engine
          ↓
 ┌─────────────────────┐
 │ 传统输入引擎         │
 │ Pinyin / Shuangpin  │
 │ Segmentation        │
 │ Dictionary          │
 └─────────┬───────────┘
           ↓
     Local AI Ranking
           ↓
      Cloud AI / LLM
           ↓
       最终表达

也就是：

输入法 Engine 负责“我输入了什么”；AI 负责“我想表达什么”。

这比“LLM 直接取代输入法”现实得多，而且实际上更先进。

一、你真正应该追求的不是 Next-Token Prediction，而是 Intent-to-Text

[KNOWN｜HIGH] 大模型的核心范式确实是根据上下文预测后续 token。

但是中文拼音输入和普通自然语言生成并不是同一个问题。

用户输入：

wo xiang chi fan

真正的问题不是：

“下一个 token 是什么？”

而是：

phonetic sequence
       ↓
possible segmentation
       ↓
possible Chinese strings
       ↓
contextual ranking
       ↓
user intent

例如：

wo xiang chi fan

可能得到：

我想吃饭
我想迟饭
我想吃烦
……

这是一个受输入约束的解码问题。

而：

我今天晚上可能

之后：

吃饭
回家
有点事
要加班
出去一下

才真正是语言模型擅长的：

Context → semantic probability distribution

所以我建议你的产品理论改成：

Lingxi 不是 Next-Token Keyboard，而是 Intent-Aware Input System。

中文可以叫：

意图感知输入系统。

这个定位实际上比“AI 键盘”更有技术含量。

二、你应该建立“三层 AI”，而不是“一层 AI”

这是我认为你整个方案里最值得重新设计的地方。

现在你的方案基本是：

传统输入法
      +
AI

我建议变成：

Layer 1
Deterministic Input Engine

Layer 2
Local Predictive AI

Layer 3
Generative AI / Agent

三个层级承担完全不同的职责。

Layer 1：确定性输入引擎

[KNOWN｜HIGH] 这一层必须极快，而且必须可以完全离线。

例如：

拼音解析
双拼解析
声调处理
模糊音
词库
分词
候选生成
emoji
数字
符号
英文混输
光标处理
marked text
退格
撤销
提交

这部分我依然强烈建议 Rust。

它的目标不是“AI”，而是：

永远不会因为 AI 挂掉而无法打字。

Layer 2：Local Predictive AI

这一层才是真正替代传统 N-gram 的地方。

例如用户输入：

服务器部署在
debian

传统系统：

de → 得
bi → 比
an → 安

Rust 输入引擎先得到候选：

Debian
德比安
……

然后 Local AI 根据上下文：

服务器部署在

判断：

Debian

概率显著提高。

所以真正的 pipeline 应该是：

Pinyin
 ↓
Candidate Generation
 ↓
AI Reranking
 ↓
Debian

而不是：

Pinyin
 ↓
LLM
 ↓
Debian

[INFERRED｜HIGH] 前者延迟、可控性、功耗和错误边界都明显更好。

三、真正的“AI 深度介入”应该发生在候选排序，而不是取代候选生成

这个区别非常重要。

传统输入法：

score =
    word_frequency

AI 输入法：

score =
    pronunciation compatibility
  + lexical frequency
  + user frequency
  + recent history
  + local context
  + semantic compatibility
  + domain context
  + user style

甚至可以抽象成：

P(text | phonetic, context, user)

这里面：

phonetic

仍然受到确定性输入引擎约束。

AI 的工作是：

P(candidate | context)

最后：

P(text | phonetic, context)

这实际上比“AI 直接生成中文”更适合输入法。

四、你的“AI 补全”思路是成立的，但应该和候选词彻底分离

你现在把两者塞进一个候选栏：

[我们开个会讨论一下吧]

这个方向不错，但架构上不要让它成为普通 candidate。

我会定义两种不同对象：

Candidate

和：

Continuation

例如用户：

今天下午我

普通候选：

去
们
想
准备

AI continuation：

们开个会讨论一下吧

这两者的语义完全不同。

因此 UI 应该：

┌─────────────────────────────────────┐
│ 去    们    想    准备               │
├─────────────────────────────────────┤
│ ✦ 们开个会讨论一下吧                 │
└─────────────────────────────────────┘

并且：

Space

不能简单等同于“接受 AI”。

我更建议：

普通 tap
→ 普通候选

明显的 AI affordance
→ 接受 continuation

因为用户必须能够清楚地知道：

“我是在继续输入，还是接受 AI 替我写？”

这是非常关键的人机边界。

五、“每次击键创建一个异步 AI Task”我不赞成

这是你当前方案里第二个比较大的架构问题。

你写的是：

每个 key
 ↓
Rust Task
 ↓
AI
 ↓
WebSocket/SSE

理论上异步，但实际上很容易形成：

k1 → request1
k2 → request2
k3 → request3
k4 → request4
...

然后：

response3
response1
response5
response2
response4

乱序回来。

于是出现一个输入法最讨厌的问题：

旧预测覆盖新状态。

六、应该采用“Generation / Epoch”机制

我会直接把 AI 调度器设计成：

InputState
      │
      ▼
Generation = 1042
      │
      ├── local inference
      │
      └── cloud inference

用户再输入一个字：

Generation = 1043

那么：

1042 的结果全部失效

只有：

result.generation == current.generation

才能渲染。

架构：

Keyboard Event
      ↓
Rust State Machine
      ↓
increment generation
      ↓
┌───────────────────┐
│ Local inference   │
│ debounce ~50-150ms│
└─────────┬─────────┘
          ↓
candidate result

         +

┌──────────────────────┐
│ AI inference         │
│ debounce ~200-500ms  │
└──────────┬───────────┘
           ↓
continuation

[INFERRED｜HIGH] 这样 AI 是真正的“异步影子进程”，而不是输入链路的一部分。

七、实际上你应该做“AI Scheduler”，而不是 AI Task

这个概念我建议直接写进架构。

AI Scheduler

负责：

Debounce
Cancellation
Priority
Context extraction
Generation validation
Model routing
Privacy policy
Network policy
Cache

例如：

快速连续打字

    ↓

不调用 Cloud LLM

    ↓

用户停顿 250ms

    ↓

Local SLM

    ↓

发现这是完整句子

    ↓

可能触发 Cloud AI

这样功耗和网络请求都会明显下降。

更进一步：

普通输入
→ Local AI

长句补全
→ Local AI

纠错按钮
→ Cloud AI

改写按钮
→ Cloud AI

总结/翻译
→ Cloud AI

Agent 操作
→ Cloud Agent

这就是所谓：

Model Routing

八、你提到的“纠错倒流”是非常好的功能，但不要直接 Diff 整个 document

这里也有一个隐患。

你现在的算法：

documentContextBeforeInput
 ↓
LLM correction
 ↓
Diff
 ↓
deleteBackward()
 ↓
insertText()

从概念上成立。

但 [KNOWN｜HIGH] iOS 给 custom keyboard 的 UITextDocumentProxy 确实可以提供光标前后上下文、选中内容，以及 insertText / deleteBackward 等操作；但这并不等价于“键盘拥有整个编辑器的完整随机访问编辑 API”。Apple 的 API 本质上是一个 text-input proxy。

因此：

“把整句话重新写回去”

风险比：

“修改刚刚由本键盘产生的这一段”

高得多。

我建议加入：

Edit Transaction

概念。

每次输入法提交：

"我以经到楼下了"

Rust 记录：

Transaction #187

inserted:
我以经到楼下了

source:
keyboard

timestamp:
...

AI 纠错得到：

我已经到楼下了

然后：

verify context
 ↓
verify generation
 ↓
verify cursor
 ↓
reverse transaction
 ↓
insert corrected text

这样比“读全文 → Diff → 删除”安全得多。

九、你的剪贴板方案基本正确，但有一个关键变化

这一部分你实际上比前面的 voice 方案靠谱。

[KNOWN｜HIGH] 当前 Apple 文档明确说明，UIPasteboard.hasStrings 这种类型检查可以用来判断是否存在字符串，而不会在系统无法判断用户意图时像真正读取 pasteboard 内容那样触发用户通知；真正读取内容则可能触发提示。

而 UIPasteControl 的设计就是让用户主动点击之后读取 pasteboard 内容，从而避免程序化读取时的提示。

因此比较正确的流程：

Keyboard
   ↓
hasStrings
   ↓
显示 ✦ 回复
   ↓
用户主动点击
   ↓
UIPasteControl / user-intent paste
   ↓
获得文本
   ↓
AI

而不是：

Keyboard
   ↓
自动读取剪贴板
   ↓
把聊天内容上传

后者在隐私体验和 Apple 审核层面都明显更危险。

十、这里有一个更大的产品机会：不要把 AI 功能设计成“按钮集合”

这是我最建议你重新思考的地方。

很多 AI Keyboard 最后会变成：

✨ Rewrite
✨ Translate
✨ Fix
✨ Reply
✨ Summarize

这其实只是：

AI 工具箱放进键盘。

我认为你应该走另一条路线：

让 AI 成为输入法的决策层。

例如：

场景 1

用户：

我明天可能要晚一点到

普通输入法：

候选词

Lingxi：

普通候选
+
语气建议
场景 2

用户语音：

那个项目啊……预算已经超了，然后我准备明天跟老板说一下

AI：

项目预算已经超支，我准备明天和老板沟通一下。
场景 3

用户：

我想让他说得委婉一点

AI 不应该把它当普通文字：

我想让他说得委婉一点

而应该理解为：

Intent:
Rewrite previous draft
Style:
Polite

最终：

李总您好，抱歉打扰一下，项目目前的预算可能有些超支，我想明天和您沟通一下后续安排。

这才是真正的：

Intent → Expression

而不是：

Input → Prediction

十一、所以我建议把整个系统定义成“Intent Bus”

这是我最想加入你方案的新东西。

                    Input Sources
                         │
          ┌──────────────┼──────────────┐
          ▼              ▼              ▼
       Keyboard         Voice        Clipboard
          │              │              │
          └──────────────┼──────────────┘
                         ▼
                    Intent Bus
                         │
        ┌────────────────┼────────────────┐
        ▼                ▼                ▼
   Text Entry       Rewrite Intent    Action Intent
        │                │                │
        ▼                ▼                ▼
  Input Engine        Local AI        Cloud Agent
        │                │                │
        └────────────────┼────────────────┘
                         ▼
                   Expression Result
                         │
                         ▼
                    textDocumentProxy

于是你的键盘就不再只是：

Keyboard

而是：

Universal Text Intent Interface

十二、语音方案反而是你现在整个设计中最大的问题

这里必须非常明确。

[KNOWN｜HIGH] Apple 当前文档仍明确说明 custom keyboard 的执行环境受到严格限制；默认状态没有网络访问、不能写共享容器。开启 RequestsOpenAccess 并获得用户的 “Allow Full Access” 后，键盘才可以访问网络以及进行一些更高级的数据处理。

更关键的是：

[KNOWN｜HIGH] Apple 当前 Custom Keyboard 文档仍写明 keyboard extension 无法直接使用麦克风。Apple 的官方旧版 Custom Keyboard 指南明确规定 custom keyboards 无 microphone access；当前 open-access 文档也把无 Full Access 时的 keyboard 明确列为 “No access to microphone and speaker”。

因此：

用户点击键盘麦克风
 ↓
Keyboard Extension
 ↓
AVAudioEngine
 ↓
Whisper

不能作为你的 iOS 正式架构假设。

这不是 Rust/Swift 的问题，是 Apple 的 extension sandbox 问题。

十三、所以 iOS 的“AI 语音输入”应该改变设计

我建议你做两个模式。

模式 A：系统 Dictation → AI Refine

这才是最现实的 iOS 第一阶段方案。

Apple 当前 HIG 甚至指出，在某些设备上系统会自动给 custom keyboard 显示 Dictation 按钮，并建议 custom keyboard 不要重复制造一个系统功能。

流程：

用户使用系统 Dictation
        ↓
得到原始文本
        ↓
Lingxi 检测文本变化
        ↓
AI Refine
        ↓
给出：
“原文 / 精炼 / 正式 / 口语”
        ↓
用户接受

例如：

语音：

那个项目啊呃预算已经超了然后我想明天跟老板说一下

系统 Dictation：

那个项目啊呃预算已经超了然后我想明天跟老板说一下

Lingxi：

✦ 项目预算已经超支，我准备明天和老板沟通一下。

这个路线完全符合你的“从听写到语义重塑”。

但注意：

你不是做语音识别，你是在做 Speech → Text → Intent → Expression 的第二阶段。

十四、模式 B：真正的 Lingxi Voice

真正的：

按下 Lingxi Mic
 ↓
实时录音
 ↓
VAD
 ↓
Speech recognition
 ↓
LLM
 ↓
Text

我建议先放到：

macOS

以及：

Lingxi iOS 主 App

中。

[INFERRED｜HIGH] macOS 的系统级输入法没有 iOS Keyboard Extension 那么严重的 microphone sandbox 限制，因此它应该成为你的“完整 AI Voice Keyboard”实验场。

iOS 则采取：

System Dictation
        +
AI Refinement

这样你不会为了追求统一体验去撞苹果平台限制。

十五、Apple 的 Foundation Models 现在值得进入你的架构，但不要把它当唯一模型

这一点是你原方案里完全没有跟上 Apple 平台变化的地方。

[KNOWN｜HIGH] 截至当前 Apple 的开发者文档，Foundation Models 已经可以直接访问 Apple Intelligence 背后的 on-device language model；它支持文本理解、生成、摘要、实体抽取、文本 refinement 等任务，同时可以接入 Private Cloud Compute 或其他模型提供商。

而且 2026 年 Apple 又增加了：

Dynamic Profiles
LanguageModel protocol
PrivateCloudComputeLanguageModel
CoreAI / MLX integration

等能力。

因此我建议你的模型路由变成：

                   AI Router
                       │
       ┌───────────────┼───────────────┐
       ▼               ▼               ▼
 Apple Foundation   Custom SLM       Cloud LLM
    Models             │               │
       │             Rust/MLX          │
       │               │               │
       └───────────────┼───────────────┘
                       ▼
                  Result Ranker

但有一个重要工程原则：

不要让输入法依赖某一个 Apple AI 模型版本。

Apple 自己的文档明确提醒，SystemLanguageModel 会随着 OS 更新而变化，因此 prompt 和行为需要持续测试。

所以你的 API 要抽象为：

LanguageModelProvider

而不是：

AppleFoundationModel

写死在业务层。

十六、最终我建议你的 AI Input Engine 变成这个结构
┌─────────────────────────────────────────────┐
│              Lingxi Platform             │
├─────────────────────────────────────────────┤
│                                             │
│  iOS Keyboard        macOS InputMethod      │
│       │                       │              │
│       └───────────┬───────────┘              │
│                   ▼                          │
│              Swift Adapter                   │
│                   │                          │
│                   ▼                          │
│              Intent API                      │
│                   │                          │
│             ┌─────▼─────┐                    │
│             │ Rust Core  │                    │
│             └─────┬─────┘                    │
│                   │                          │
│      ┌────────────┼─────────────┐             │
│      ▼            ▼             ▼             │
│ Input Engine   State Engine   Context Engine │
│      │            │             │             │
│ Pinyin         Editing       Local Context    │
│ Dictionary     Cursor        User Profile     │
│ Segmentation   Transaction    History         │
│ Candidate      Undo                          │
│      │            │             │             │
│      └────────────┼─────────────┘             │
│                   ▼                          │
│               AI Router                      │
│                   │                          │
│        ┌──────────┼──────────┐                │
│        ▼          ▼          ▼                │
│     Local SLM   Apple FM   Cloud LLM         │
│        │          │          │                │
│        └──────────┼──────────┘                │
│                   ▼                          │
│               Intent Model                   │
│                   │                          │
│          ┌────────┼────────┐                 │
│          ▼        ▼        ▼                 │
│       Predict   Rewrite   Action              │
│          │        │        │                 │
│          └────────┼────────┘                 │
│                   ▼                          │
│              Output Plan                     │
│                   │                          │
│                   ▼                          │
│              Swift Adapter                   │
│                   │                          │
│                   ▼                          │
│            Host Text Field                   │
└─────────────────────────────────────────────┘
十七、你的“双轨”应该进一步升级成“三轨”

你现在：

Fast Track
Slow Track

我建议：

Track A — Real-time
Track B — Predictive
Track C — Generative

分别严格限制。

Track A：≤ 一个输入周期
Key event
 ↓
Rust
 ↓
Candidate

必须完全本地。

Track B：几十到几百毫秒
Context
 ↓
Local SLM
 ↓
Rerank / autocomplete

失败直接丢弃。

Track C：用户显式意图
Rewrite
Reply
Translate
Correct
Voice refine
Agent

允许：

500ms
1s
2s

甚至更长。

因为这时候用户已经主动要求 AI。

十八、这会自然形成一个非常漂亮的产品哲学

传统输入法：

键盘
 ↓
字

现代输入法：

键盘
 ↓
语言
 ↓
上下文
 ↓
意图
 ↓
表达

更进一步：

键盘 ─┐
语音 ─┤
剪贴板 ┤
         ↓
      Intent
         ↓
      Expression
         ↓
        Text

这才是我认为你这个项目真正值得做的“护城河”。

十九、最后给你一个我认为比原方案准确很多的正式定义

我建议你以后在项目 README / Architecture 文档里，不要写：

“彻底抛弃传统输入法流水线。”

而写：

Lingxi is an intent-aware input system, not merely an AI-enhanced keyboard.

Lingxi preserves a deterministic local input engine for phonetic decoding, candidate generation, editing, and text commitment, while introducing an AI inference layer that models context, intent, continuation, rewriting, and expression.

The deterministic engine guarantees low-latency and offline functionality. Local models provide continuous contextual prediction, while larger generative models are invoked selectively for high-level intent operations such as rewriting, correction, translation, reply generation, and voice refinement.

The AI does not replace the input engine. It orchestrates it.

中文就是：

灵犀不是“加了 AI 的输入法”，而是“以意图为核心的输入系统”。

它保留确定性的本地输入引擎，负责拼音解析、候选生成、编辑和文本提交；AI 则负责理解上下文、判断意图、预测表达、改写文本以及进行多模态转换。

输入引擎保证确定性与即时响应，AI 负责不确定性与智能表达。

AI 不取代输入引擎，而是编排输入引擎。

[INFERRED｜HIGH] 这才是我建议你最终采用的方向。

尤其考虑你前面已经决定采用 Rust Core + Swift Apple Platform Layer，这个 AI 架构与之前的语言架构实际上可以非常自然地合并：Rust 不再只是“拼音算法库”，而是整个 Deterministic Input Engine + Context State + AI Orchestration Runtime；Swift 则掌握 UIKit/InputMethodKit、Apple Foundation Models、系统生命周期、权限与 UI。

还有一个现实约束必须直接写进架构：Apple 当前要求键盘即使没有 Full Access/网络也必须保持可用，因此你的“AI 键盘”在关闭 Full Access 后，必须退化成一个完整可用的本地输入法，而不是失效的 AI 外壳。

[CONFIDENCE: HIGH]

[KNOWN｜HIGH] 关于 iOS 语音这一点，我建议你把原方案直接改掉：不要把“Keyboard Extension 直接录音 → Whisper”作为 iOS 架构前提。 当前 Apple 文档仍把 custom keyboard 的 microphone 能力列为受限能力，且 Apple 当前审核规则要求键盘即使无 Full Access/网络也必须能够正常工作。

[INFERRED｜HIGH] 如果继续往下设计，我下一步会把这个方案进一步落成一份真正可以开始编码的 Lingxi v1 Architecture：包括 Rust crate 划分、Swift target 划分、FFI API、Intent 数据结构、AI Router、三轨 scheduler、上下文缓存、候选/continuation 协议，以及 iOS/macOS 两套具体调用链。这样就可以直接拿去让 Codex/Claude Code 按这个架构开始实现。