# 数据生产流水线。全部产物在 data/（gitignore）。用法：make all；开发迭代：make all LIMIT=3000
DATA    ?= data
RAW     := $(DATA)/raw
CORPUS  := $(DATA)/corpus
GEN     := $(DATA)/generated
OUT     := $(DATA)/out
LIMIT   ?=
LIMIT_FLAG := $(if $(LIMIT),--limit $(LIMIT),)

PY      := uv run --directory tools/corpus python -m lingxi_corpus.cli
LXB     := cargo run --release -q -p lx-build --
LINGXI  := cargo run --release -q -p lingxi-cli --
DATE    ?= $(shell date +%F)
# base 变体：make base BASE_NAME=base-b4 PACK_FLAGS="--min-bigram 4"
#           make base BASE_NAME=base-s512 BASE_SUCCESSORS=512（重建剪枝前的默认基线）
BASE_NAME ?= base
BASE_SUCCESSORS ?= 256
PACK_FLAGS ?=
EVAL_DIR  := docs/eval
HAND      := assets/eval/hand-200.tsv
HAND_TYPO := assets/eval/hand-200-typo.tsv
HAND_FUZZY := assets/eval/hand-200-fuzzy.tsv
TYPO_SEED ?= 20260923
FUZZY_RULES ?= z_zh,in_ing,n_l
EVAL_DICT ?= $(OUT)/$(BASE_NAME).lx
# $(PY) 的工作目录是 tools/corpus，所以这个路径相对它；其余路径相对仓库根。
SOURCES := sources.toml
RIME    := $(RAW)/rime-ice
PYD     := $(RAW)/pinyin-data
PHR     := $(RAW)/phrase-pinyin-data

# 与 sources.toml 一致；写进 META 与 NOTICE。
V_RIME  := 158d8a21
V_PYD   := 923b108d
V_PHR   := cee0ed6e
V_WIKI  := 20231101.zh@b04c8d1c
V_LCCC  := base@5bd582fa

LIC := assets/licenses
# 各 .lx 涉及的许可来源目录（assets/licenses/<x>/），顺序对应 NOTICE 里追加许可全文的顺序。
NOTICE_SRCS_SEED := pinyin-data unicode phrase-pinyin-data lccc
NOTICE_SRCS_BASE := rime-ice pinyin-data unicode phrase-pinyin-data lccc wikipedia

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

.PHONY: all download corpus vocab counts seed base keys eval hand-keys hand-typo hand-fuzzy check clean-data dirs

all: seed base keys check

# data/ 是 gitignore 的，全新 checkout 上不存在；lx-build 的 Writer::write_to 不建父目录，
# 所以每个会往 data/ 下写文件的目标都先依赖这个，保证目录链存在。
dirs:
	mkdir -p $(RAW) $(CORPUS) $(GEN) $(GEN)/counts/seed $(GEN)/counts/base $(OUT)

download: dirs
	$(PY) download --sources $(SOURCES) --raw ../../$(RAW)

corpus: dirs download
	$(PY) clean-wiki --raw ../../$(RAW) --out ../../$(CORPUS)/wiki.all.txt $(LIMIT_FLAG)
	$(PY) clean-lccc --raw ../../$(RAW) --out ../../$(CORPUS)/lccc.all.txt $(LIMIT_FLAG)
	$(PY) heldout --input ../../$(CORPUS)/wiki.all.txt --train ../../$(CORPUS)/wiki.txt --heldout ../../$(CORPUS)/heldout-wiki.txt
	$(PY) heldout --input ../../$(CORPUS)/lccc.all.txt --train ../../$(CORPUS)/lccc.txt --heldout ../../$(CORPUS)/heldout-lccc.txt

vocab: dirs download
	$(LXB) import-rime \
	  --dict $(RIME)/cn_dicts/8105.dict.yaml \
	  --dict $(RIME)/cn_dicts/base.dict.yaml \
	  --dict $(RIME)/cn_dicts/ext.dict.yaml \
	  --dict $(RIME)/cn_dicts/tencent.dict.yaml \
	  --dict "$(RIME)/cn_dicts/others.dict.yaml:叠字" \
	  --char-table $(RIME)/cn_dicts/8105.dict.yaml \
	  --char-fallback $(PYD)/pinyin.txt \
	  --phrases $(PHR)/pinyin.txt \
	  --primary $(PYD)/kMandarin_8105.txt \
	  --out $(GEN)/vocab-base.tsv --report $(GEN)/import-base.md \
	  --samples $(GEN)/import-base-samples.md
	$(LXB) import-seed --tghz $(PYD)/kTGHZ2013.txt --primary $(PYD)/kMandarin_8105.txt \
	  --phrases $(PHR)/pinyin.txt --out $(GEN)/vocab-seed.tsv

counts: dirs corpus vocab
	$(LXB) count --vocab $(GEN)/vocab-base.tsv --corpus $(CORPUS)/wiki.txt --corpus $(CORPUS)/lccc.txt --out $(GEN)/counts/base
	$(LXB) count --vocab $(GEN)/vocab-seed.tsv --corpus $(CORPUS)/lccc.txt --out $(GEN)/counts/seed

seed: dirs counts
	$(LXB) pack --vocab $(GEN)/vocab-seed.tsv --counts $(GEN)/counts/seed --out $(OUT)/seed.lx \
	  --name seed --license "MIT AND Unicode-3.0" \
	  --attribution "lingxi seed.lx: pinyin-data (Unihan kTGHZ2013 / kMandarin_8105), phrase-pinyin-data, language model from LCCC-base" \
	  --source "pinyin-data=$(V_PYD)=MIT" --source "phrase-pinyin-data=$(V_PHR)=MIT" --source "LCCC=$(V_LCCC)=MIT" \
	  --max-successors 256 \
	  --report $(GEN)/report-seed.md --notice $(OUT)/NOTICE-seed.txt --probe 我 --probe 你 --probe 好
	$(call append_licenses,$(OUT)/NOTICE-seed.txt,$(NOTICE_SRCS_SEED))

base: dirs counts
	$(LXB) pack --vocab $(GEN)/vocab-base.tsv --counts $(GEN)/counts/base --out $(OUT)/$(BASE_NAME).lx \
	  --name base --license GPL-3.0-only \
	  --attribution "lingxi base.lx: rime-ice dictionaries (GPL-3.0-only), readings from pinyin-data / phrase-pinyin-data, language model from Chinese Wikipedia and LCCC-base" \
	  --source "rime-ice=$(V_RIME)=GPL-3.0-only" --source "pinyin-data=$(V_PYD)=MIT" --source "phrase-pinyin-data=$(V_PHR)=MIT" \
	  --source "wikipedia-zh=$(V_WIKI)=CC-BY-SA-3.0 AND GFDL-1.3-or-later" --source "LCCC=$(V_LCCC)=MIT" \
	  --max-successors $(BASE_SUCCESSORS) \
	  --report $(GEN)/report-$(BASE_NAME).md --notice $(OUT)/NOTICE-$(BASE_NAME).txt --probe 我 --probe 你 --probe 好 --probe 的 $(PACK_FLAGS)
	$(call append_licenses,$(OUT)/NOTICE-$(BASE_NAME).txt,$(NOTICE_SRCS_BASE))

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

# 重生成 hand-200 的按键列：句子取自现有文件第一列（跳过 # 行），头部注释原样保留。
hand-keys:
	grep '^#' $(HAND) > $(HAND).head
	grep -v '^#' $(HAND) | cut -f1 > $(HAND).src
	$(LXB) keys --vocab $(GEN)/vocab-base.tsv --unigram $(GEN)/counts/base/unigram.tsv --input $(HAND).src --out $(HAND).body
	cat $(HAND).head $(HAND).body > $(HAND)
	rm -f $(HAND).head $(HAND).src $(HAND).body
	@test $$(grep -vc '^#' $(HAND)) -eq 200 || { echo "FAIL: hand-200 must keep 200 rows (keys dropped some)"; exit 1; }

# 拼写扰动集（spec §9.2 / §11.2）：句子取 hand-200 第一列，头部注释原样保留，再加一行说明第 4 列。
# $(1) = 输出文件，$(2) = --perturb 参数，$(3) = 说明行。
define perturbed_hand
	grep '^#' $(HAND) > $(1).head
	printf '%s\n' '$(3)' >> $(1).head
	grep -v '^#' $(HAND) | cut -f1 > $(1).src
	$(LXB) keys --vocab $(GEN)/vocab-base.tsv --unigram $(GEN)/counts/base/unigram.tsv --input $(1).src --out $(1).body $(2)
	cat $(1).head $(1).body > $(1)
	rm -f $(1).head $(1).src $(1).body
	@test $$(grep -vc '^#' $(1)) -eq 200 || { echo "FAIL: $(1) must keep 200 rows"; exit 1; }
endef

hand-typo:
	$(call perturbed_hand,$(HAND_TYPO),--perturb neighbor --seed $(TYPO_SEED),# 扰动：make hand-typo（lx-build keys --perturb neighbor --seed $(TYPO_SEED)）；每句一个完整音节内一次同排邻键替换，只动全拼列；第 4 列 = 被替换键在全拼列中的偏移（不评分）。)

hand-fuzzy:
	$(call perturbed_hand,$(HAND_FUZZY),--perturb fuzzy=$(FUZZY_RULES),# 扰动：make hand-fuzzy（lx-build keys --perturb fuzzy=$(FUZZY_RULES)）；命中规则的音节全部改写为模糊对应音节（多个取 id 最小），全拼与小鹤两列都改写；第 4 列 = 被改写音节的序号（逗号分隔，不评分）。)

check:
	@seed=$$(wc -c < $(OUT)/seed.lx); base=$$(wc -c < $(OUT)/base.lx); \
	echo "seed.lx $$seed bytes, base.lx $$base bytes"; \
	test $$seed -le 8388608 || { echo "FAIL: seed.lx over 8MB"; exit 1; }; \
	test $$base -le 41943040 || echo "WARN: base.lx over 40MB (spec allows up to 60MB pending eval)"; \
	test $$base -le 62914560 || { echo "FAIL: base.lx over 60MB"; exit 1; }
	$(LINGXI) query nihao --dict $(OUT)/base.lx --limit 3
	$(LINGXI) query hcde --scheme xiaohe --dict $(OUT)/base.lx --limit 3
	$(LXB) report $(OUT)/base.lx --word 我 --top 10

clean-data:
	rm -rf $(CORPUS) $(GEN) $(OUT)
