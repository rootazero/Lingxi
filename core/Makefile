# 数据生产流水线。从单仓库根先 cd core，再 make all；开发迭代：make all LIMIT=3000。
# 全部产物在当前 workspace 的 data/（gitignore），不是单仓库根目录。
DATA    ?= data
RAW     := $(DATA)/raw
CORPUS  := $(DATA)/corpus
GEN     := $(DATA)/generated
OUT     := $(DATA)/out
LIMIT   ?=
LIMIT_FLAG := $(if $(LIMIT),--limit $(LIMIT),)

PY      := uv run --directory tools/corpus python -m corpus.cli
LXB     := cargo run --release -q -p lx-build --
LINGXI  := cargo run --release -q -p cli --
DATE    ?= $(shell date +%F)
# base 变体：make base BASE_NAME=base-b4 BASE_MIN_BIGRAM=4
#           make base BASE_NAME=base-s512 BASE_SUCCESSORS=512（重建剪枝前的默认基线）
#           make base BASE_NAME=base-600k BASE_MAX_ENTRIES=600000（旧 60 万上限；不要经 PACK_FLAGS 传 --max-entries，clap 拒绝重复参数）
BASE_NAME ?= base
BASE_SUCCESSORS ?= 256
# 网页语料并入词间转移后，min-bigram 5 在体积与长句收益间折中：8 方案 × 3 集首选 1856 → 1936，
# 不剪（3）为 1944 但体积 169 MB；见 ../docs/eval/2026-12-16-web-bigram-base.md。
BASE_MIN_BIGRAM ?= 5
# 大而全词库不裁词条（0 = 全量）。60 万上限会把低频三字词（捞好处、施害者）裁掉，而领域库只收
# ≥4 字，这批词两头落空；全量后 8 种输入方案 × 3 个留出集无一格退步，
# 见 ../docs/eval/2026-12-16-comprehensive-base-coverage.md。
BASE_MAX_ENTRIES ?= 0
# base.lx 体积门禁 130 MiB：网页转移并入后实测 123,563,760 B（约 117.8 MiB），留约 10% 余量；防失控上限。
BASE_SIZE_LIMIT ?= 136314880
PACK_FLAGS ?=
EVAL_DIR  := ../docs/eval
HAND      := assets/eval/hand-200.tsv
HAND_TYPO := assets/eval/hand-200-typo.tsv
HAND_FUZZY := assets/eval/hand-200-fuzzy.tsv
TYPO_SEED ?= 20260930
FUZZY_RULES ?= z_zh,in_ing,n_l
EVAL_DICT ?= $(OUT)/$(BASE_NAME).lx
PYTHON3 ?= python3
EXPERIMENTS ?= $(DATA)/experiments
EXPERIMENT_CONFIG ?= $(EXPERIMENTS)/local.json
BUILD_RECORD ?= $(EXPERIMENTS)/build-d/build.json
NEIGHBOR_SCHEME ?= quanpin
EXP := env PYTHONPATH=tools/experiments $(PYTHON3) -m experiments
# $(PY) 的工作目录是 tools/corpus，所以这个路径相对它；其余路径相对 Rust workspace core/。
SOURCES := sources.toml
PYD     := $(RAW)/pinyin-data
PHR     := $(RAW)/phrase-pinyin-data
THUOCL  := $(RAW)/thuocl
WX      := $(RAW)/rime-wanxiang

# 与 sources.toml 一致；写进 META 与 NOTICE。
V_PYD    := 923b108d
V_PHR    := cee0ed6e
V_THUOCL := a30ce79d
# 万象拼音词库钉在 tag v18.1.4（v18.1.4..HEAD 对 dicts/ 零差异）。
V_WX     := 242d79e8
V_WIKI   := 20231101.zh@b04c8d1c
V_LCCC   := base@5bd582fa
V_WEB    := cmn_Hani/000_00000@af9c1333

# 词库层级（嵌套）：basic ⊂ category ⊂ comprehensive。
#   basic        = pinyin-data + phrase-pinyin-data（seed.lx；新包不再捆绑，仅供构建与旧安装迁移）
#   category     = basic + THUOCL 领域类别词（category.lx）
#   comprehensive = rime-wanxiang + basic + THUOCL 领域类别词（base.lx）
# 「其它所有词库都是基础词库的扩充」：类别层与大而全层都必须包含基础词库的全部词条。
# 文件名是宿主与下载契约的一部分，保持不变；basic 的 seed 仅保留构建质量门禁与旧安装迁移用途，
# 不表示新安装包继续捆绑 seed。层级 id 只写进 META 的 name。
# category 当前只作数据层：引擎不加载它，但 base 与它共享同一批类别词。
CATEGORY_NAME       ?= category
CATEGORY_DISPLAY    ?= 类别词库
CATEGORY_DESC       ?= 基础词库 + 领域类别词（THUOCL），按灵犀语料重算词频；当前只作数据层，引擎不加载
CATEGORY_MIN_COUNT  ?= 2
CATEGORY_SUCCESSORS ?= 256
# 类别词库体积门禁 12 MiB：三层各有各的语料语言模型（基础层与类别层仅 LCCC，
# 大而全层是维基 + LCCC），体积差异主要来自词条数；体积门禁是防失控上限，
# 不是层级标识。真实体积由全量构建实测确定（全量实测 7.24 MiB），届时可再收紧。
CATEGORY_SIZE_LIMIT ?= 12582912
# 领域词库（domain.lx）：从大而全词表里筛出的 **≥4 字**长词条，独立产物、首启下载。
# 1–3 字词已经由基础词库覆盖，领域层的价值在专名、成语与长术语（如「渊海子平」）。
# 引擎只把它当**词条来源**：不装语言模型（pack 用 --max-successors 0），也不裁剪
# （--max-entries 0，862,255 条一条不丢）。
DOMAIN_MIN_CHARS    ?= 4
DOMAIN_DISPLAY      ?= 领域词库
DOMAIN_DESC         ?= 从大而全词库中筛出的 4 字及以上长词条（专名、成语、术语）；独立 domain.lx，只贡献词条与一元打分，不携带语言模型
# 领域层体积门禁 40 MiB：全量实测 38,328,352 B（约 36.6 MiB），取 40 MiB 留约 9% 余量。
# 与 base.lx 的门禁同构：防失控上限，不是层级标识。
DOMAIN_SIZE_LIMIT   ?= 41943040
RETAINED_BASE_LAMBDA ?= 0.8
RETAINED_BASE_KAPPA ?= 100
RETAINED_BASE_MIN_BIGRAM ?= 3
BASIC_DISPLAY       ?= 基础词库
BASIC_DESC          ?= 高频基础词，供构建质量门禁与旧安装迁移，不进新安装包
BASE_DISPLAY        ?= 大而全词库
BASE_DESC           ?= 万象拼音词库全量词 + 基础词库 + 全部类别词的完整词库；语言模型派生自中文维基（share-alike）与 LCCC，词间转移另计 FineWeb-2 中文网页一个分片，整体按 CC-BY-SA-3.0 传播，首启下载，不进安装包

LIC := assets/licenses
# 各 .lx 涉及的许可来源目录（assets/licenses/<x>/），顺序对应 NOTICE 里追加许可全文的顺序。
NOTICE_SRCS_SEED     := pinyin-data unicode phrase-pinyin-data lccc
NOTICE_SRCS_BASE     := rime-wanxiang pinyin-data unicode phrase-pinyin-data lccc wikipedia thuocl fineweb-2
NOTICE_SRCS_CATEGORY := thuocl pinyin-data unicode phrase-pinyin-data lccc
# 领域层与 base 层同词源、同计数语料（counts/base 含维基），所以许可栈也完全相同。
NOTICE_SRCS_DOMAIN   := rime-wanxiang pinyin-data unicode phrase-pinyin-data lccc thuocl wikipedia
NOTICE_SRCS_BASE_WX  := rime-wanxiang pinyin-data unicode phrase-pinyin-data lccc thuocl

# lx-build pack --notice 只写来源列表，不含许可全文；这里在其后追加每个来源目录下
# assets/licenses/<x>/LICENSE*（可能不止一个文件，如 wikipedia 的 LICENSE-CC-BY-SA-3.0.txt）
# 的逐字内容，让 NOTICE 单独构成完整的合规包。$(1) = NOTICE 文件路径，$(2) = 来源目录列表。
define append_licenses
	for src in $(2); do \
	  printf '\n==== %s ====\n\n' "$$src" >> $(1); \
	  for f in $(LIC)/$$src/LICENSE*; do \
	    [ -f "$$f" ] && cat "$$f" >> $(1); \
	  done; \
	done
endef

# base-wx 变体（comprehensive-wanxiang → base-wx.lx）与 base.lx **共享同一份词表**
# `vocab-base.tsv`，两者只差计数语料：base.lx 用 wiki + LCCC，base-wx.lx 只用 LCCC
# （它是全宽松许可变体）。所以这里只剩一条 count，由 WX_GOALS 守卫：只有命令行直接点
# `base-wx` 时才执行，默认 `make all` 一条都不跑。
# 策略检查以 dry-run 查看展开后的 counts 命令。
WX_GOALS := $(if $(filter base-wx,$(MAKECMDGOALS)),1)
WX_COUNT := $(LXB) count --vocab $(GEN)/vocab-base.tsv --corpus $(CORPUS)/lccc.txt --out $(GEN)/counts/base-wx

.PHONY: all download corpus lexicon lexicon-thuocl lexicon-english lexicon-wanxiang english-pack english-levels english-notice emoji-pack emoji-download vocab counts seed category domain base base-wx retained-base keys eval hand-keys hand-typo hand-fuzzy check check-policy check-nesting check-nesting-wx check-wx clean-data dirs

# 顺序固定：先基础，再大而全（首启下载），最后类别（自有 counts/category）。
all: seed base category domain english-pack emoji-pack keys check

# data/ 是 gitignore 的，全新 checkout 上不存在；lx-build 的 Writer::write_to 不建父目录，
# 所以每个会往 data/ 下写文件的目标都先依赖这个，保证目录链存在。
dirs:
	mkdir -p $(RAW) $(CORPUS) $(GEN) $(GEN)/counts/seed $(GEN)/counts/category $(GEN)/counts/base $(GEN)/counts/base-wx $(GEN)/wanxiang $(OUT)

download: dirs
	$(PY) download --sources $(SOURCES) --raw ../../$(RAW)

corpus: dirs download
	$(PY) clean-wiki --raw ../../$(RAW) --out ../../$(CORPUS)/wiki.all.txt $(LIMIT_FLAG)
	$(PY) clean-lccc --raw ../../$(RAW) --out ../../$(CORPUS)/lccc.all.txt $(LIMIT_FLAG)
	$(PY) clean-web --raw ../../$(RAW) --out ../../$(CORPUS)/web.txt $(LIMIT_FLAG)
	$(PY) heldout --input ../../$(CORPUS)/wiki.all.txt --train ../../$(CORPUS)/wiki.txt --heldout ../../$(CORPUS)/heldout-wiki.txt
	$(PY) heldout --input ../../$(CORPUS)/lccc.all.txt --train ../../$(CORPUS)/lccc.txt --heldout ../../$(CORPUS)/heldout-lccc.txt

# 词表资产：类别词表进 .lx，英文词表只作数据资产。
# 两个子命令的 --raw 口径相同：都是 raw 根目录（$(RAW)）。`thuocl` 自己在 raw 根下找
# `thuocl/data/THUOCL_*.txt`，`english` 要同时读 esdb / typos / cspell-software-terms
# 三个来源目录，同样以 raw 根为基准。若同事实现的参数名与此不同，以工具 --help 为准，
# 改这里即可。
# 英文词表（english-words.tsv / english-typos.tsv）不进任何 .lx：.lx 的键空间只有
# 414 个无声调拼音音节，没有容纳英文词的键空间；这两个产物供纠错/资产实验单独取用。
lexicon-thuocl: dirs download
	$(PY) lexicon thuocl --raw ../../$(RAW) --out ../../$(GEN)/thuocl-words.tsv --report ../../$(GEN)/report-lexicon-thuocl.md

# 英文资源格式：`v2` = `english-resource-v2`（版本头 +
# `key/display/frequency_milli/frequency_source/provenance/categories` 六列）；`v1` = 历史两列
# `词形<TAB>类别`。默认 `v2`：Rust `EnglishIndex` 已按版本头解析 v2，宿主的 Swift
# `EnglishLexicon` 也已有版本头 precheck / 空资源回退，不会再静默降级。`v1` 只作为对照旧
# 解析器的逃生舱（`make english-pack ENGLISH_RESOURCE_FORMAT=v1`），默认流水线不再产出。
# 频率列仍是哨兵 `-` / `rank-fallback`：真实频率源审计未通过，下游只能按类别派生 rank。
ENGLISH_RESOURCE_FORMAT ?= v2

EMOJI_OVERRIDES := assets/emoji/emoji-overrides.tsv
EMOJI_OUT       := $(OUT)/emoji-annotations.tsv
EMOJI_NOTICE    := $(OUT)/NOTICE-emoji.txt
EMOJI_SEARCH_ALIASES := assets/emoji/search-aliases.tsv
EMOJI_SYMBOLS  := assets/emoji/symbols.tsv
EMOJI_SEARCH_OUT := $(OUT)/emoji-search.tsv

lexicon-english: dirs download
	$(PY) lexicon english --raw ../../$(RAW) --out ../../$(GEN)/english-words.tsv --typos-out ../../$(GEN)/english-typos.tsv --report ../../$(GEN)/report-lexicon-english.md --format $(ENGLISH_RESOURCE_FORMAT)

# rime-wanxiang 上游词表不能直接喂 import-rime：权重列有 `6N` / `10s` 这类尾缀（Rust 侧重
# weight.parse() 失败即中止整个文件），还有缺权重列、非汉字文本、> 8 音节的行政地名。
# 清洗在 Python 侧做（corpus/lexicon/wanxiang.py），产物保持上游 YAML 头 + Tab 三列，
# 没问题的行逐字节复制。它挂进 lexicon 聚合目标：默认流水线的大而全词源就是它。
lexicon-wanxiang: dirs download
	$(PY) lexicon wanxiang --raw ../../$(RAW) --out ../../$(GEN)/wanxiang --report ../../$(GEN)/report-lexicon-wanxiang.md

# 聚合目标：三本词表（类别词表 / 英文词表 / 万象大而全词表）。注册表里 english-words
# 的 build_target 是 english-pack（安装产物），生成步骤仍叫 lexicon-english。
lexicon: lexicon-thuocl lexicon-english lexicon-wanxiang

# 英文词表的**安装产物**：把 $(GEN)/english-words.tsv 原子复制到 $(OUT)，供 macOS
# 打包脚本随 seed.lx 一起注入 .app/Contents/Resources/english-words.tsv。
#
# 为什么单独一层：`lexicon-english` 只负责生成（带 download 依赖，会去拉上游源码），
# 安装产物必须能在不重跑 lexicon 的情况下被 `make all` / 打包脚本消费；注册表里
# `english-words` 的 build_target 指的就是这个 target（policy 只校验 target 存在）。
#
# 英文**绝不**进任何 .lx：.lx 的键空间只有 414 个无声调拼音音节，这里只交付一个
# 独立的数据资产，运行时由宿主进程读文件，不联网。文件名固定 `english-words.tsv`：
# 它是 bundle 白名单与 `verify-navigation-bundle.sh` 的 `generated.englishWordsSha256`
# 对账键，换格式（v1/v2）只改字节不改文件名，所以 hash/manifest 链路无需改动。
english-pack: dirs lexicon-english english-levels english-notice
	@test "$(ENGLISH_RESOURCE_FORMAT)" = v2 || echo "english-pack: WARN 产出 $(ENGLISH_RESOURCE_FORMAT) 历史两列格式；默认宿主读 v2 版本头，v1 只用于对照旧解析器" >&2
	@src=$(GEN)/english-words.tsv; dst=$(OUT)/english-words.tsv; \
	test -s "$$src" || { echo "english-pack: 缺少 $$src（先跑 make lexicon-english）" >&2; exit 1; }; \
	cp "$$src" "$$dst.tmp"; \
	mv "$$dst.tmp" "$$dst"; \
	echo "english-pack: $$dst ($$(wc -c < "$$dst") bytes)"

# 英文词表的来源与许可全文，随 english-words.tsv 一起分发。不依赖 download，可单独运行。
ENGLISH_SOURCES := esdb cspell-software-terms typos
english-notice: dirs
	@dst=$(OUT)/NOTICE-english.txt; \
	for src in $(ENGLISH_SOURCES); do \
	    test -s "$(LIC)/$$src/LICENSE" || { echo "english-notice: 缺少 $(LIC)/$$src/LICENSE" >&2; exit 1; }; \
	done; \
	printf 'Lingxi English resource (english-words.tsv)\n\nSources: %s.\nThe complete license text of every source follows.\n' "$(ENGLISH_SOURCES)" > "$$dst"
	$(call append_licenses,$(OUT)/NOTICE-english.txt,$(ENGLISH_SOURCES))
	@echo "english-notice: $(OUT)/NOTICE-english.txt"

# 引擎只从 english-words.tsv 同目录读取 levels-en.tsv 来放行英文前缀补全；缺它只剩精确
# 匹配。Windows 调试构建直接读 $(OUT)，所以与已安装词库一样把等级表和声明放在旁边。
# 不依赖 download，已有词表的检出可单独 `make english-levels`。
english-levels: dirs
	@for name in levels-en.tsv NOTICE-levels-en.txt; do \
		src=$(DATA)/levels/$$name; dst=$(OUT)/$$name; \
		test -s "$$src" || { echo "english-levels: 缺少 $$src" >&2; exit 1; }; \
		cp "$$src" "$$dst.tmp" && mv "$$dst.tmp" "$$dst" || exit 1; \
	done; \
	echo "english-levels: $(OUT)/levels-en.tsv"

emoji-pack: dirs
	$(PY) lexicon emoji --raw ../../$(RAW) --overrides ../../$(EMOJI_OVERRIDES) --search-aliases ../../$(EMOJI_SEARCH_ALIASES) --symbols ../../$(EMOJI_SYMBOLS) --out ../../$(EMOJI_OUT) --search-out ../../$(EMOJI_SEARCH_OUT) --notice ../../$(EMOJI_NOTICE)

emoji-download: dirs
	$(PY) lexicon emoji --download --raw ../../$(RAW) --overrides ../../$(EMOJI_OVERRIDES) --out ../../$(EMOJI_OUT) --notice ../../$(EMOJI_NOTICE)

# 词表构建（分层：basic ⊂ category ⊂ comprehensive）。五步固定顺序：
#   1. import-seed   基础词库词表        → vocab-basic.tsv
#   2. import-rime   万象清洗后的三本词表  → vocab-rime.tsv
#                    （rime-wanxiang 的 zi / jichu / diming，见 lexicon-wanxiang）
#   3. merge-vocab   大而全第 1 步：万象词表 ∪ 基础词库 → vocab-comprehensive.tsv
#                   （base 赢：base 的行逐字节不动，只追加 add 里 text 不在 base 的词；
#                     补进万象词表没有的基础词，实测 2,586 个词形；
#                     --add-flag basic 给基础层的词打 FLAG_BASIC，大而全层裁剪时不被挤掉）
#   4. import-lexicon 大而全第 2 步：上一步 + THUOCL 类别词 → vocab-base.tsv
#                   （不加 --base-flag：基础位已在第 3 步打好）
#   5. import-lexicon 类别层：基础词库 + THUOCL 类别词 → vocab-category.tsv
#                   （--base-flag basic：base 就是基础词库本身；
#                     --out-category 只含基础词库没有的类别词，仅作统计/审计，不打包）
#
# 关键语义：类别层的去重基准是**基础词库**（不是大而全词表）——这是「其它词库都是基础词库
# 的扩充」的直接后果；大而全层则先 merge 基础词库、再并类别词。
vocab: dirs download lexicon
	$(LXB) import-seed --tghz $(PYD)/kTGHZ2013.txt --primary $(PYD)/kMandarin_8105.txt \
	  --phrases $(PHR)/pinyin.txt \
	  --out $(GEN)/vocab-basic.tsv
	$(LXB) import-rime \
	  --dict $(GEN)/wanxiang/zi.dict.yaml \
	  --dict $(GEN)/wanxiang/jichu.dict.yaml \
	  --dict $(GEN)/wanxiang/diming.dict.yaml \
	  --char-table $(GEN)/wanxiang/zi.dict.yaml \
	  --char-fallback $(PYD)/pinyin.txt \
	  --phrases $(PHR)/pinyin.txt \
	  --primary $(PYD)/kMandarin_8105.txt \
	  --out $(GEN)/vocab-rime.tsv --report $(GEN)/report-import-rime.md \
	  --samples $(GEN)/samples-import-rime.md
	$(LXB) merge-vocab --base $(GEN)/vocab-rime.tsv --add $(GEN)/vocab-basic.tsv \
	  --add-flag basic \
	  --out $(GEN)/vocab-comprehensive.tsv --report $(GEN)/report-merge.md
	$(LXB) import-lexicon --vocab $(GEN)/vocab-comprehensive.tsv --words $(GEN)/thuocl-words.tsv \
	  --primary $(PYD)/kMandarin_8105.txt --phrases $(PHR)/pinyin.txt \
	  --out $(GEN)/vocab-base.tsv \
	  --report $(GEN)/report-import-lexicon-base.md --samples $(GEN)/samples-base.txt
	$(LXB) import-lexicon --vocab $(GEN)/vocab-basic.tsv --words $(GEN)/thuocl-words.tsv \
	  --primary $(PYD)/kMandarin_8105.txt --phrases $(PHR)/pinyin.txt --base-flag basic \
	  --out $(GEN)/vocab-category.tsv --out-category $(GEN)/vocab-category-only.tsv \
	  --report $(GEN)/report-import-lexicon-category.md --samples $(GEN)/samples-category.txt
#   6. filter-vocab  领域层词表：vocab-base.tsv 里文本 ≥ $(DOMAIN_MIN_CHARS) 字的词条 → vocab-domain.tsv
#                   （只筛不重排：留下的行逐字节原样搬运，行序与输入一致；
#                     1–3 字词已由基础/大而全层覆盖，领域层只收长词条 → 专名、成语、长术语）
	$(LXB) filter-vocab --vocab $(GEN)/vocab-base.tsv --min-chars $(DOMAIN_MIN_CHARS) \
	  --out $(GEN)/vocab-domain.tsv --report $(GEN)/report-filter-domain.md

# 三层各跑各的切词统计，口径按许可隔离：
#   counts/base     = vocab-base.tsv     + wiki + LCCC → base.lx（CC-BY-SA-3.0 share-alike 层，可以用维基）
#   counts/seed     = vocab-basic.tsv    + LCCC      → seed.lx（宽松许可，只用 MIT 语料）
#   counts/category = vocab-category.tsv + LCCC      → category.lx（宽松许可，只用 MIT 语料）
# 类别层不能用 counts/base：维基是 CC-BY-SA-3.0 AND GFDL-1.3-or-later（share-alike），
# 维基派生的语言模型不能藏在标着 "MIT AND Unicode-3.0" 的产物里。
# 统计类别层必须用 vocab-category.tsv（基础 + 类别词），不能用 vocab-category-only.tsv：
# segment 的规则是「单字不在词表里的字是边界、二元不跨越它」，只含类别词的词表覆盖不了
# 日常语料的大部分汉字，单独切会让整段语料变成 Break、计数≈0。
# counts/base-wx 是 base-wx.lx 的计数，与 counts/base 用同一份词表、**只用 LCCC**：维基是
# CC-BY-SA-3.0 AND GFDL-1.3-or-later（share-alike），其派生语言模型不能进标称全宽松
# （CC-BY-4.0 AND MIT AND Unicode-3.0）的 base-wx.lx——与 seed / category 同一口径。
# 代价是这一层少了维基语料的覆盖（base.lx 有），可接受性靠 eval 判断。
# 由 WX_GOALS 守卫，只有命令行直接点 base-wx 时才执行。

# 仅在独立 DATA 下显式传入相对路径，如 APPROVED_VOCAB=approved/name.tsv。
# 三列 TSV 来自已审核的中文维基词汇。保留原词表给 base-wx 和其他非维基层。
APPROVED_VOCAB ?=
BASE_VOCAB := $(GEN)/vocab-base.tsv
DOMAIN_VOCAB := $(GEN)/vocab-domain.tsv
ifneq ($(strip $(APPROVED_VOCAB)),)
BASE_VOCAB := $(GEN)/vocab-base-approved.tsv
DOMAIN_VOCAB := $(GEN)/vocab-domain-approved.tsv
APPROVED_NOTICE := . Includes approved vocabulary derived from Chinese Wikipedia (CC-BY-SA-3.0 AND GFDL-1.3-or-later)

.PHONY: approved-vocab
approved-vocab: dirs vocab
	$(LXB) import-tsv --input $(DATA)/$(APPROVED_VOCAB) --out $(GEN)/vocab-approved.tsv
	$(LXB) merge-vocab --base $(GEN)/vocab-base.tsv --add $(GEN)/vocab-approved.tsv \
	  --out $(BASE_VOCAB) --report $(GEN)/report-merge-approved.md
	$(LXB) filter-vocab --vocab $(BASE_VOCAB) --min-chars $(DOMAIN_MIN_CHARS) \
	  --out $(DOMAIN_VOCAB) --report $(GEN)/report-filter-domain-approved.md

counts: approved-vocab
endif

counts: dirs corpus vocab
	$(LXB) count --vocab $(BASE_VOCAB) --corpus $(CORPUS)/wiki.txt --corpus $(CORPUS)/lccc.txt --bigram-corpus $(CORPUS)/web.txt --out $(GEN)/counts/base
	$(LXB) count --vocab $(GEN)/vocab-basic.tsv --corpus $(CORPUS)/lccc.txt --out $(GEN)/counts/seed
	$(LXB) count --vocab $(GEN)/vocab-category.tsv --corpus $(CORPUS)/lccc.txt --out $(GEN)/counts/category
	@if [ -n "$(WX_GOALS)" ]; then $(WX_COUNT) ; fi

seed: dirs counts
	$(LXB) pack --vocab $(GEN)/vocab-basic.tsv --counts $(GEN)/counts/seed --out $(OUT)/seed.lx \
	  --name basic --display-name $(BASIC_DISPLAY) --description "$(BASIC_DESC)" \
	  --license "MIT AND Unicode-3.0" \
	  --attribution "lingxi 基础词库 (basic, seed.lx): readings from pinyin-data (Unihan kTGHZ2013 / kMandarin_8105) and phrase-pinyin-data, language model from LCCC-base" \
	  --source "pinyin-data=$(V_PYD)=MIT" --source "phrase-pinyin-data=$(V_PHR)=MIT" --source "LCCC=$(V_LCCC)=MIT" \
	  --max-successors 256 \
	  --report $(GEN)/report-seed.md --notice $(OUT)/NOTICE-seed.txt --probe 我 --probe 你 --probe 好
	$(call append_licenses,$(OUT)/NOTICE-seed.txt,$(NOTICE_SRCS_SEED))

# 类别词库：引擎当前不加载，只作数据层（同一批类别词也并进了 base.lx）。
# --counts 用自己的 counts/category（vocab-category.tsv + LCCC），不共用 counts/base：
# counts/base 里含维基语料（CC-BY-SA-3.0 AND GFDL-1.3-or-later），而类别层的许可表达式是
# 纯宽松的 "MIT AND Unicode-3.0"，维基派生的语言模型不能进纯宽松产物。基础层 seed.lx
# 早就用同样的理由只用 LCCC（counts/seed）。
# --min-category-count 2：该词在灵犀自有语料（LCCC）里被切分出来的次数 < 2 就丢弃
# （0 = 不设门槛）。
category: dirs counts
	$(LXB) pack --vocab $(GEN)/vocab-category.tsv --counts $(GEN)/counts/category --out $(OUT)/$(CATEGORY_NAME).lx \
	  --name $(CATEGORY_NAME) --display-name $(CATEGORY_DISPLAY) --description "$(CATEGORY_DESC)" \
	  --license "MIT AND Unicode-3.0" \
	  --attribution "lingxi 类别词库 (category, category.lx): base layer (pinyin-data / phrase-pinyin-data) plus THUOCL domain terms (MIT) with counts recomputed on lingxi corpus, language model from LCCC-base; data layer only, not loaded by the engine" \
	  --source "thuocl=$(V_THUOCL)=MIT" --source "pinyin-data=$(V_PYD)=MIT" --source "phrase-pinyin-data=$(V_PHR)=MIT" --source "LCCC=$(V_LCCC)=MIT" \
	  --min-category-count $(CATEGORY_MIN_COUNT) --max-successors $(CATEGORY_SUCCESSORS) \
	  --report $(GEN)/report-category.md --notice $(OUT)/NOTICE-category.txt --probe 三国 --probe 银行
	$(call append_licenses,$(OUT)/NOTICE-category.txt,$(NOTICE_SRCS_CATEGORY))

# 领域词库（domain.lx）：从大而全词表里筛出的 ≥ $(DOMAIN_MIN_CHARS) 字长词条，独立产物、首启下载。
# 与其它层的关系：领域层不是「更大的一层」，而是**只有词条的旁路词典**——
#   * --vocab  $(GEN)/vocab-domain.tsv（filter-vocab 从 vocab-base.tsv 筛出，只进不出）；
#   * --counts $(GEN)/counts/base（与 base.lx 同一份计数，含维基，所以许可栈也相同）；
#   * --max-entries 0     不裁剪：862,255 条长词条一条不丢（领域层的价值就是召回）；
#   * --max-successors 0  不装语言模型：引擎只把它当词条来源（`Base::with_domain`），
#                        空后继表也避免了它被误认成 base 的语言模型；
#   * --min-category-count 0 不做类别词门槛：领域层的词来自大而全词表，不是 THUOCL 补词。
domain: dirs counts
	$(LXB) pack --vocab $(DOMAIN_VOCAB) --counts $(GEN)/counts/base --out $(OUT)/domain.lx \
	  --name domain --display-name $(DOMAIN_DISPLAY) --description "$(DOMAIN_DESC)" \
	  --license "CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0" \
	  --attribution "lingxi 领域词库 (domain, domain.lx): the >= $(DOMAIN_MIN_CHARS)-character entries of the comprehensive vocabulary (rime-wanxiang dictionaries CC-BY-4.0, tag v18.1.4, plus the basic layer from pinyin-data / phrase-pinyin-data and THUOCL domain terms, MIT); unigram statistics from the comprehensive counts, which are derived from Chinese Wikipedia (CC-BY-SA-3.0 AND GFDL-1.3-or-later) and LCCC-base (MIT): because it contains Wikipedia-derived statistics, the whole artifact is distributed under CC-BY-SA-3.0 with attribution and share-alike obligations. Entries only — no language model (--max-successors 0)$(APPROVED_NOTICE)" \
	  --source "rime-wanxiang=$(V_WX)=CC-BY-4.0" --source "pinyin-data=$(V_PYD)=MIT" --source "phrase-pinyin-data=$(V_PHR)=MIT" --source "thuocl=$(V_THUOCL)=MIT" \
	  --source "wikipedia-zh=$(V_WIKI)=CC-BY-SA-3.0 AND GFDL-1.3-or-later" --source "LCCC=$(V_LCCC)=MIT" \
	  --min-category-count 0 --max-entries 0 --max-successors 0 \
	  --report $(GEN)/report-domain.md --notice $(OUT)/NOTICE-domain.txt --probe 渊海子平 --probe 我
	$(call append_licenses,$(OUT)/NOTICE-domain.txt,$(NOTICE_SRCS_DOMAIN))

base: dirs counts
	$(LXB) pack --vocab $(BASE_VOCAB) --counts $(GEN)/counts/base --out $(OUT)/$(BASE_NAME).lx \
	  --name comprehensive --display-name $(BASE_DISPLAY) --description "$(BASE_DESC)" \
	  --license "CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0 AND ODC-By-1.0" \
	  --attribution "lingxi 大而全词库 (comprehensive, base.lx): rime-wanxiang dictionaries (CC-BY-4.0, tag v18.1.4) plus the basic layer (pinyin-data / phrase-pinyin-data) and THUOCL domain terms (MIT). Language model derived from Chinese Wikipedia (CC-BY-SA-3.0 AND GFDL-1.3-or-later) and LCCC-base (MIT); word-to-word transitions additionally counted from one FineWeb-2 cmn_Hani shard (HuggingFaceFW/fineweb-2, ODC-By-1.0, subject to the Common Crawl Terms of Use): because it contains Wikipedia-derived statistics, the whole artifact is distributed under CC-BY-SA-3.0 with attribution and share-alike obligations$(APPROVED_NOTICE)" \
	  --source "rime-wanxiang=$(V_WX)=CC-BY-4.0" --source "pinyin-data=$(V_PYD)=MIT" --source "phrase-pinyin-data=$(V_PHR)=MIT" --source "thuocl=$(V_THUOCL)=MIT" \
	  --source "wikipedia-zh=$(V_WIKI)=CC-BY-SA-3.0 AND GFDL-1.3-or-later" --source "LCCC=$(V_LCCC)=MIT" \
	  --source "FineWeb-2=$(V_WEB)=ODC-By-1.0" \
	  --max-successors $(BASE_SUCCESSORS) --min-bigram $(BASE_MIN_BIGRAM) --max-entries $(BASE_MAX_ENTRIES) \
	  --report $(GEN)/report-$(BASE_NAME).md --notice $(OUT)/NOTICE-$(BASE_NAME).txt --probe 我 --probe 你 --probe 好 --probe 的 $(PACK_FLAGS)
	$(call append_licenses,$(OUT)/NOTICE-$(BASE_NAME).txt,$(NOTICE_SRCS_BASE))

# 冻结词表后的实验性 base 配方：先按旧词表选择并导出，再只对冻结成员重算计数，
# 最终 pack 关闭成员筛选。它不改变 `base` 的默认语义，也不覆盖正式 base.lx。
# 所有路径均可由 DATA 覆盖；调用方应传入已经由 guard 构建的绝对 LXB。
retained-base: dirs
	@mkdir -p $(GEN)/retained/base $(OUT)
	$(LXB) count --vocab $(GEN)/vocab-base.tsv --corpus $(CORPUS)/wiki.txt --corpus $(CORPUS)/lccc.txt --out $(GEN)/retained/base/selection-counts --min-bigram $(RETAINED_BASE_MIN_BIGRAM)
	$(LXB) pack --vocab $(GEN)/vocab-base.tsv --counts $(GEN)/retained/base/selection-counts --out $(GEN)/retained/base/selection.lx \
	  --name comprehensive-selection --license "CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0" \
	  --lambda $(RETAINED_BASE_LAMBDA) --kappa $(RETAINED_BASE_KAPPA) --min-bigram $(RETAINED_BASE_MIN_BIGRAM) \
	  --max-successors $(BASE_SUCCESSORS) --retained-vocab-out $(GEN)/retained/base/vocab.tsv \
	  --report $(GEN)/retained/base/report-selection.md --ambiguous-min-count 150 --min-category-count 0 $(PACK_FLAGS)
	$(LXB) count --vocab $(GEN)/retained/base/vocab.tsv --corpus $(CORPUS)/wiki.txt --corpus $(CORPUS)/lccc.txt --out $(GEN)/retained/base/counts --min-bigram $(RETAINED_BASE_MIN_BIGRAM) --character
	$(LXB) pack --vocab $(GEN)/retained/base/vocab.tsv --counts $(GEN)/retained/base/counts --char-counts $(GEN)/retained/base/counts --out $(OUT)/base-retained.lx \
	  --name comprehensive-retained --display-name "$(BASE_DISPLAY)（冻结成员）" --description "$(BASE_DESC)；成员先冻结后重算语言模型" \
	  --license "CC-BY-SA-3.0 AND GFDL-1.3-or-later AND MIT AND Unicode-3.0" \
	  --lambda $(RETAINED_BASE_LAMBDA) --kappa $(RETAINED_BASE_KAPPA) --min-bigram $(RETAINED_BASE_MIN_BIGRAM) \
	  --max-successors $(BASE_SUCCESSORS) --max-entries 0 --ambiguous-min-count 0 --min-category-count 0 \
	  --report $(GEN)/report-base-retained.md --probe 我 --probe 你 --probe 好 --probe 的

# 万象变体：大而全词库的全宽松许可版本（comprehensive-wanxiang → base-wx.lx）。
# 词表与 base.lx **完全相同**（万象清洗后三本词表 + 基础词库 + THUOCL 类别词），
# 差异只在语言模型：本变体只用 LCCC（counts/base-wx），所以整条许可栈全宽松
# （CC-BY-4.0 AND MIT AND Unicode-3.0）。维基是 CC-BY-SA-3.0 AND GFDL-1.3-or-later，
# 其派生语言模型不能进标称全宽松的产物，一旦引入整层就要跟着 share-alike——那与
# 「这一层将来可随包分发」的目标直接矛盾。代价是本变体失去维基语料的覆盖（base.lx 有）。
#   make base-wx
base-wx: dirs counts
	$(LXB) pack --vocab $(GEN)/vocab-base.tsv --counts $(GEN)/counts/base-wx --out $(OUT)/base-wx.lx \
	  --name comprehensive-wanxiang --display-name 大而全词库（万象） --description "万象拼音词库全量词 + 基础词库 + 全部类别词的完整词库；CC-BY-4.0 全宽松许可，首启下载，不进安装包" \
	  --license "CC-BY-4.0 AND MIT AND Unicode-3.0" \
	  --attribution "lingxi 大而全词库（万象）(comprehensive-wanxiang, base-wx.lx): rime-wanxiang dictionaries (CC-BY-4.0, tag v18.1.4) plus the basic layer (pinyin-data / phrase-pinyin-data) and THUOCL domain terms (MIT), language model from LCCC-base" \
	  --source "rime-wanxiang=$(V_WX)=CC-BY-4.0" --source "pinyin-data=$(V_PYD)=MIT" --source "phrase-pinyin-data=$(V_PHR)=MIT" --source "thuocl=$(V_THUOCL)=MIT" \
	  --source "LCCC=$(V_LCCC)=MIT" \
	  --min-category-count 0 --max-successors $(BASE_SUCCESSORS) \
	  --report $(GEN)/report-base-wx.md --notice $(OUT)/NOTICE-base-wx.txt --probe 我 --probe 你 --probe 好 --probe 的 $(PACK_FLAGS)
	$(call append_licenses,$(OUT)/NOTICE-base-wx.txt,$(NOTICE_SRCS_BASE_WX))

keys: dirs counts
	$(LXB) keys --vocab $(GEN)/vocab-base.tsv --unigram $(GEN)/counts/base/unigram.tsv --input $(CORPUS)/heldout-wiki.txt --out $(CORPUS)/heldout-wiki.tsv
	$(LXB) keys --vocab $(GEN)/vocab-base.tsv --unigram $(GEN)/counts/base/unigram.tsv --input $(CORPUS)/heldout-lccc.txt --out $(CORPUS)/heldout-lccc.tsv

# 六份基线报告。用 release 二进制；每集每方案 1–5 分钟。
eval:
	mkdir -p $(EVAL_DIR)
	for set in wiki lccc; do for scheme in quanpin xiaohe; do \
	  $(LINGXI) eval --set $(CORPUS)/heldout-$$set.tsv --scheme $$scheme --dict $(EVAL_DICT) \
	    --report $(EVAL_DIR)/$(DATE)-$$set-$$scheme.md || exit 1; \
	done; done
	for scheme in quanpin xiaohe; do \
	  $(LINGXI) eval --set $(HAND) --scheme $$scheme --dict $(EVAL_DICT) \
	    --report $(EVAL_DIR)/$(DATE)-hand-200-$$scheme.md || exit 1; \
	done

# 规范读音生成临时键，再比较数据行；原始文件、注释和历史扰动文件只读。
hand-keys:
	mkdir -p "$(EXPERIMENTS)/hand-key-check"
	$(LXB) keys --vocab "$(GEN)/vocab-base.tsv" --unigram "$(GEN)/counts/base/unigram.tsv" --input "$(HAND)" --readings assets/eval/hand-200.readings.json --out "$(EXPERIMENTS)/hand-key-check/encoded.tsv" --generation-record "$(EXPERIMENTS)/hand-key-check/generation.json"
	$(PYTHON3) -c 'from pathlib import Path; import sys; lines=Path(sys.argv[1]).read_text().splitlines(); Path(sys.argv[2]).write_text("\n".join(s for s in lines if s.strip() and not s.lstrip().startswith("#"))+"\n")' "$(HAND)" "$(EXPERIMENTS)/hand-key-check/original.tsv"
	cmp "$(EXPERIMENTS)/hand-key-check/original.tsv" "$(EXPERIMENTS)/hand-key-check/encoded.tsv"

# 构建记录及本地配置先通过实验工具生成；输出目录非空时换 EXPERIMENTS 或目录名。
hand-typo:
	$(EXP) generate --config "$(EXPERIMENT_CONFIG)" --build-record "$(BUILD_RECORD)" --dataset hand-200 --vocab "$(GEN)/vocab-base.tsv" --unigram "$(GEN)/counts/base/unigram.tsv" --perturb neighbor --neighbor-scheme $(NEIGHBOR_SCHEME) --seed $(TYPO_SEED) --output "$(EXPERIMENTS)/hand-neighbor-$(NEIGHBOR_SCHEME)"

hand-fuzzy:
	$(EXP) generate --config "$(EXPERIMENT_CONFIG)" --build-record "$(BUILD_RECORD)" --dataset hand-200 --vocab "$(GEN)/vocab-base.tsv" --unigram "$(GEN)/counts/base/unigram.tsv" --perturb fuzzy=$(FUZZY_RULES) --seed $(TYPO_SEED) --output "$(EXPERIMENTS)/hand-fuzzy"

# 策略校验：注册表 ↔ Makefile ↔ sources.toml ↔ 许可目录的一致性（10 项检查）。
# 只读仓库里的静态文件，不联网、不读 data/ 下的产物，所以可以在 check 之前跑。
check-policy:
	$(PY) check-policy

# 嵌套验证：基础 ⊂ 类别 ⊂ 大而全；领域层从大而全**源词表**筛出的旁路子集，允许包含被 base.lx 600k 裁掉的词。
# 导出词库的全部词条做集合差集；任何一个上层缺下层的词，就是层级塌了（当初没给基础/类别词预留名额时真实发生过：
# 大而全缺 17,495 个基础词、46,501 个类别词）。同时检查打包报告里的名额溢出计数和 domain 源词表闭包。
check-nesting: dirs
	@for t in seed category base domain; do \
	  cargo run --release -q -p dict --example dump_words -- $(OUT)/$$t.lx | LC_ALL=C sort -u > $(GEN)/words-$$t.txt; \
	done
	@miss=$$(comm -23 $(GEN)/words-seed.txt $(GEN)/words-category.txt | wc -l | tr -d ' '); \
	 echo "seed ⊄ category: $$miss"; test $$miss -eq 0 || { echo "FAIL: 基础词库有 $$miss 个词不在类别词库里"; exit 1; }
	@miss=$$(comm -23 $(GEN)/words-category.txt $(GEN)/words-base.txt | wc -l | tr -d ' '); \
	 echo "category ⊄ base: $$miss"; test $$miss -eq 0 || { echo "FAIL: 类别词库有 $$miss 个词不在大而全词库里"; exit 1; }
	@miss=$$(comm -23 $(GEN)/words-seed.txt $(GEN)/words-base.txt | wc -l | tr -d ' '); \
	 echo "seed ⊄ base: $$miss"; test $$miss -eq 0 || { echo "FAIL: 基础词库有 $$miss 个词不在大而全词库里"; exit 1; }
	@tail -n +2 $(GEN)/vocab-base.tsv | cut -f1 | LC_ALL=C sort -u > $(GEN)/words-vocab-base.txt
	@miss=$$(comm -23 $(GEN)/words-domain.txt $(GEN)/words-vocab-base.txt | wc -l | tr -d ' '); \
	 echo "domain ⊄ vocab-base: $$miss"; test $$miss -eq 0 || { echo "FAIL: 领域词库有 $$miss 个词不在大而全源词表里"; exit 1; }
	@extra=$$(comm -13 $(GEN)/words-seed.txt $(GEN)/words-category.txt | wc -l | tr -d ' '); \
	 echo "category 独有词: $$extra"; test $$extra -ge 1000 || { echo "FAIL: 类别词库只比基础词库多 $$extra 个词，类别层形同虚设"; exit 1; }
	@for r in $(GEN)/report-category.md $(GEN)/report-base.md; do \
	  [ -f $$r ] || continue; \
	  pb=$$(sed -n 's/.*of which basic tier (reservation overflow): \([0-9][0-9]*\).*/\1/p' $$r); \
	  pc=$$(sed -n 's/.*of which category tier (reservation overflow): \([0-9][0-9]*\).*/\1/p' $$r); \
	  if [ "$${pb:-0}" -gt 0 ] || [ "$${pc:-0}" -gt 0 ]; then \
	    echo "FAIL: $$r 报告有基础词 $${pb:-0} / 类别词 $${pc:-0} 被名额溢出截断，嵌套已破"; exit 1; \
	  fi; \
	done

# 万象变体专用断言，**故意不挂进默认 check**：base-wx.lx 是旁路产物，默认流水线不应
# 要求它存在（它会连带重算 counts/base，代价十几分钟）。与 check-nesting 同构，只是上层
# 换成 base-wx.lx，并额外读 report-base-wx.md 的名额溢出计数。
#   make base-wx && make check-nesting-wx && make check-wx
check-nesting-wx: dirs
	@[ -f $(OUT)/base-wx.lx ] || { echo "FAIL: 缺少 $(OUT)/base-wx.lx，先跑 make base-wx"; exit 1; }
	@for t in seed category base-wx; do \
	  cargo run --release -q -p dict --example dump_words -- $(OUT)/$$t.lx | LC_ALL=C sort -u > $(GEN)/words-$$t.txt; \
	done
	@miss=$$(comm -23 $(GEN)/words-seed.txt $(GEN)/words-category.txt | wc -l | tr -d ' '); \
	 echo "seed ⊄ category: $$miss"; test $$miss -eq 0 || { echo "FAIL: 基础词库有 $$miss 个词不在类别词库里"; exit 1; }
	@miss=$$(comm -23 $(GEN)/words-category.txt $(GEN)/words-base-wx.txt | wc -l | tr -d ' '); \
	 echo "category ⊄ base-wx: $$miss"; test $$miss -eq 0 || { echo "FAIL: 类别词库有 $$miss 个词不在万象大而全词库里"; exit 1; }
	@miss=$$(comm -23 $(GEN)/words-seed.txt $(GEN)/words-base-wx.txt | wc -l | tr -d ' '); \
	 echo "seed ⊄ base-wx: $$miss"; test $$miss -eq 0 || { echo "FAIL: 基础词库有 $$miss 个词不在万象大而全词库里"; exit 1; }
	@r=$(GEN)/report-base-wx.md; \
	 [ -f $$r ] || { echo "FAIL: 缺少 $$r"; exit 1; }; \
	 pb=$$(sed -n 's/.*of which basic tier (reservation overflow): \([0-9][0-9]*\).*/\1/p' $$r); \
	 pc=$$(sed -n 's/.*of which category tier (reservation overflow): \([0-9][0-9]*\).*/\1/p' $$r); \
	 echo "report-base-wx 名额溢出: basic $${pb:-0} / category $${pc:-0}"; \
	 if [ "$${pb:-0}" -gt 0 ] || [ "$${pc:-0}" -gt 0 ]; then \
	   echo "FAIL: $$r 报告有基础词 $${pb:-0} / 类别词 $${pc:-0} 被名额溢出截断，嵌套已破"; exit 1; \
	 fi

# 万象变体体积门禁 + 查询冒烟。门禁与注册表 comprehensive-wanxiang 的 size_limit 一致
# （62,914,560 B = 60 MiB），40 MiB 以上只 WARN；与 check 对 base.lx 的口径同构。
check-wx:
	@[ -f $(OUT)/base-wx.lx ] || { echo "FAIL: 缺少 $(OUT)/base-wx.lx，先跑 make base-wx"; exit 1; }
	@size=$$(wc -c < $(OUT)/base-wx.lx); \
	 echo "base-wx.lx $$size bytes"; \
	 test $$size -le 41943040 || echo "WARN: base-wx.lx over 40MB (variant, spec allows up to 60MB pending eval)"; \
	 test $$size -le 62914560 || { echo "FAIL: base-wx.lx over 60MB"; exit 1; }
	@out=$$($(LINGXI) query wo --dict $(OUT)/base-wx.lx --limit 3) || exit 1; echo "$$out"; \
	 echo "$$out" | grep -q '1\. 我' || { echo "FAIL: query wo 首选不是 我"; exit 1; }
	@out=$$($(LINGXI) query zhongguo --dict $(OUT)/base-wx.lx --limit 3) || exit 1; echo "$$out"; \
	 echo "$$out" | grep -q '1\. 中国' || { echo "FAIL: query zhongguo 首选不是 中国"; exit 1; }
	@out=$$($(LINGXI) query fufangdanshen --dict $(OUT)/base-wx.lx --limit 3) || exit 1; echo "$$out"; \
	 echo "$$out" | grep -q '1\. 复方丹参' || { echo "FAIL: query fufangdanshen 首选不是 复方丹参"; exit 1; }

check: check-policy check-nesting
	@seed=$$(wc -c < $(OUT)/seed.lx); base=$$(wc -c < $(OUT)/base.lx); category=$$(wc -c < $(OUT)/$(CATEGORY_NAME).lx); domain=$$(wc -c < $(OUT)/domain.lx); \
	echo "seed.lx $$seed bytes, category.lx $$category bytes, base.lx $$base bytes, domain.lx $$domain bytes"; \
	test $$seed -le 8388608 || { echo "FAIL: seed.lx over 8MB"; exit 1; }; \
	test $$category -le $(CATEGORY_SIZE_LIMIT) || { echo "FAIL: category.lx over $(CATEGORY_SIZE_LIMIT) bytes"; exit 1; }; \
	test $$base -le $(BASE_SIZE_LIMIT) || { echo "FAIL: base.lx over $(BASE_SIZE_LIMIT) bytes"; exit 1; }; \
	test $$domain -le $(DOMAIN_SIZE_LIMIT) || { echo "FAIL: domain.lx over $(DOMAIN_SIZE_LIMIT) bytes"; exit 1; }
	$(LINGXI) query nihao --dict $(OUT)/base.lx --limit 3
	$(LINGXI) query sanguo --dict $(OUT)/$(CATEGORY_NAME).lx --limit 3
	$(LINGXI) query hcde --scheme xiaohe --dict $(OUT)/base.lx --limit 3
	@out=$$($(LINGXI) query yuanhaiziping --dict $(OUT)/domain.lx --limit 3) || exit 1; echo "$$out"; \
	 echo "$$out" | grep -q '1\. 渊海子平' || { echo "FAIL: query yuanhaiziping 首选不是 渊海子平（领域词库没收到该专名）"; exit 1; }
	$(LXB) report $(OUT)/base.lx --word 我 --top 10

# Optional auxiliary data is built independently from the pinyin lexicon.
# Cache the two official CNS ZIPs and GF 0023-2020 PDF under AUX_SOURCES first.
AUX_SOURCES ?= data/sources/auxiliary
.PHONY: auxiliary-pack
auxiliary-pack:
	$(PYTHON3) tools/auxiliary/package_strokes.py --sources "$(AUX_SOURCES)" --output "$(OUT)"

# Auxiliary code tables are generated from the pinned rime-wanxiang source table.
# release mode emits only the cleared schemes; local mode emits every scheme for
# the user's own machine and is never published.
WANXIANG_CSV ?= data/sources/auxiliary/aux_code.csv
AUX_MODE ?= release
ifeq ($(AUX_MODE),local)
AUX_WANXIANG_OUT := $(OUT)/auxiliary-local
else
AUX_WANXIANG_OUT := $(OUT)/auxiliary
endif
.PHONY: auxiliary-wanxiang
auxiliary-wanxiang:
	$(PYTHON3) tools/auxiliary/build_wanxiang.py --source "$(WANXIANG_CSV)" --output "$(AUX_WANXIANG_OUT)" --mode "$(AUX_MODE)"

clean-data:
	rm -rf $(CORPUS) $(GEN) $(OUT)
