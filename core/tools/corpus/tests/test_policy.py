"""词库策略检查器（corpus/policy.py）的离线单元测试。

用 tmp_path 造一个迷你仓库（dictionaries.toml + Makefile + sources.toml +
assets/licenses/），逐项验证 8 项检查的「通过」与「失败」两种情形；最后用真实
仓库跑一遍，保证检查器没写歪。
"""

from __future__ import annotations

import shutil
import subprocess
import tomllib
from pathlib import Path

import pytest

from corpus.policy import _counts_sources, check_policy, main

CORE_DIR = Path(__file__).resolve().parents[3]

REGISTRY = """\
[[dictionary]]
id = "basic"
display_name = "基础词库"
description = "通用词条"
file = "seed.lx"
license = "MIT AND Unicode-3.0"
delivery = "migration"
build_target = "seed"
sources = ["pinyin-data"]
notice = ["pinyin-data"]
merged_into = ["comprehensive"]
vocab_file = "vocab-basic.tsv"
min_count = 0
size_limit = 8388608

[[dictionary]]
id = "comprehensive"
display_name = "大而全词库"
description = "完整词库"
file = "base.lx"
license = "GPL-3.0-only"
delivery = "download"
build_target = "base"
sources = ["example-src", "pinyin-data"]
notice = ["example-src", "pinyin-data"]
merged_into = []
vocab_file = "vocab-base.tsv"
vocab_baseline = "basic"
lexicon_words = "thuocl-words.tsv"
min_count = 0
size_limit = 62914560

[[asset]]
id = "english-words"
display_name = "英文词表"
description = "英文拼写词表"
license = "MIT"
delivery = "asset"
build_target = "lexicon-english"
sources = ["esdb"]
notice = ["esdb"]
merged_into = []
min_count = 0
size_limit = 0
"""

MAKEFILE = r"""
DATA ?= data
RAW  := $(DATA)/raw
GEN  := $(DATA)/generated
OUT  := $(DATA)/out
LIC  := assets/licenses
LXB := lx-build

 define append_licenses
\tfor src in $(2); do printf '%s' "$$src" >> $(1); for f in $(LIC)/$$src/LICENSE*; do cat "$$f" >> $(1); done; done
 endef

NOTICE_SRCS_SEED := pinyin-data
NOTICE_SRCS_BASE := example-src pinyin-data

dirs:
\tmkdir -p $(RAW)

vocab: dirs
\t$(LXB) import-seed --tghz $(PD)/kTGHZ2013.txt --out $(GEN)/vocab-basic.tsv
\t$(LXB) import-rime --dict $(RIME)/cn_dicts/8105.dict.yaml --out $(GEN)/vocab-rime.tsv
\t$(LXB) merge-vocab --base $(GEN)/vocab-rime.tsv --add $(GEN)/vocab-basic.tsv --out $(GEN)/vocab-comprehensive.tsv
\t$(LXB) import-lexicon --vocab $(GEN)/vocab-comprehensive.tsv --words $(GEN)/thuocl-words.tsv --out $(GEN)/vocab-base.tsv

seed: dirs
\t$(LXB) pack --vocab $(GEN)/vocab-basic.tsv --out $(OUT)/seed.lx \\
\t  --name basic --display-name 基础词库 --description "基础词库" \\
\t  --license "MIT AND Unicode-3.0" \\
\t  --report $(GEN)/report-seed.md --notice $(OUT)/NOTICE-seed.txt
\t$(call append_licenses,$(OUT)/NOTICE-seed.txt,$(NOTICE_SRCS_SEED))

base: dirs
\t$(LXB) pack --vocab $(GEN)/vocab-base.tsv --out $(OUT)/base.lx \\
\t  --name comprehensive --display-name 大而全词库 --description "大而全词库" \\
\t  --license GPL-3.0-only \\
\t  --report $(GEN)/report-base.md --notice $(OUT)/NOTICE-base.txt
\t$(call append_licenses,$(OUT)/NOTICE-base.txt,$(NOTICE_SRCS_BASE))

lexicon-english: dirs
\t$(PY) lexicon english --raw ../../$(RAW) --out $(GEN)/english-words.tsv

check:
\tseed=$$(wc -c < $(OUT)/seed.lx); base=$$(wc -c < $(OUT)/base.lx); \\
\ttest $$seed -le 8388608 || { echo FAIL; exit 1; }; \\
\ttest $$base -le 62914560 || { echo FAIL; exit 1; }
"""

# 假仓库的 sources.toml：`example-src` 只是一个「GPL 系上游」的合成样本，
# 用来驱动 check2 / check8 的 copyleft 判定，不代表本仓库引用任何真实来源。
SOURCES = """\
[pinyin-data]
kind = "git"
url = "https://example.invalid/pinyin-data.git"
revision = "923b108d"
files = []
license = "MIT"

[example-src]
kind = "git"
url = "https://example.invalid/example-src.git"
revision = "158d8a21"
files = []
license = "GPL-3.0-only"

[esdb]
kind = "git"
url = "https://example.invalid/wordlist.git"
revision = "1e5b7d3a"
files = []
license = "MIT"
"""


def _write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def make_repo(tmp_path: Path) -> Path:
    """造一个迷你仓库，返回 core/ 目录。"""
    core = tmp_path / "core"
    _write(core / "dictionaries.toml", REGISTRY)
    _write(core / "Makefile", MAKEFILE.replace(r"\t", "\t").replace("\\\\\n", "\\\n"))
    _write(core / "tools/corpus/sources.toml", SOURCES)
    for name in ("pinyin-data", "example-src", "esdb"):
        _write(core / "assets/licenses" / name / "LICENSE", "MIT License\n")
    # 只有 SOURCE.md、没有 LICENSE 的目录（本仓库的 shuangpin 就是这样）：
    # 不算孤立来源，也不该被 check3 追究（它不在任何 notice 里）。
    _write(core / "assets/licenses/shuangpin/SOURCE.md", "# 双拼键位表\n")
    return core


def patch(path: Path, old: str, new: str) -> None:
    text = path.read_text(encoding="utf-8")
    assert old in text, f"{path} 里找不到 {old!r}"
    path.write_text(text.replace(old, new), encoding="utf-8")


def problems_of(core: Path) -> list[str]:
    return check_policy(core)


def assert_fails(problems: list[str], number: int, needle: str = "") -> None:
    prefix = f"check{number}:"
    matches = [p for p in problems if p.startswith(prefix)]
    assert matches, f"期望有 {prefix} 的问题，实际：{problems}"
    if needle:
        assert any(needle in p for p in matches), f"{matches} 里没有 {needle!r}"


# --- 全绿 ----------------------------------------------------------------


def test_mini_repo_is_green(tmp_path):
    assert problems_of(make_repo(tmp_path)) == []


def test_real_repo_is_green():
    """真实仓库必须全绿：这条能防住检查器写歪。"""
    assert check_policy(CORE_DIR) == []


def test_main_reports_ok(tmp_path, capsys):
    core = make_repo(tmp_path)
    assert main(["--core-dir", str(core)]) == 0
    out = capsys.readouterr().out
    assert "check-policy: OK" in out
    assert "2 dictionaries + 1 asset" in out


def test_main_reports_failure(tmp_path, capsys):
    core = make_repo(tmp_path)
    patch(core / "Makefile", "NOTICE_SRCS_SEED := pinyin-data", "NOTICE_SRCS_SEED := pinyin-data x")
    assert main(["--core-dir", str(core)]) == 1
    err = capsys.readouterr().err
    assert "check4:" in err


def test_registry_rejects_duplicate_ids(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "dictionaries.toml", 'id = "comprehensive"', 'id = "basic"')
    assert any(p.startswith("registry:") and "duplicate id" in p for p in problems_of(core))


def test_registry_rejects_unknown_delivery(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "dictionaries.toml", 'delivery = "migration"', 'delivery = "package"')
    assert any(p.startswith("registry:") and "delivery" in p for p in problems_of(core))


def test_basic_migration_delivery_keeps_seed_build_target(tmp_path):
    core = make_repo(tmp_path)
    problems = problems_of(core)
    assert not [p for p in problems if p.startswith("check8:")]
    registry = tomllib.loads((CORE_DIR / "dictionaries.toml").read_text())
    basic = next(entry for entry in registry["dictionary"] if entry["id"] == "basic")
    assert (basic["delivery"], basic["build_target"]) == ("migration", "seed")


@pytest.mark.parametrize(("old", "new", "field"), [
    ('size_limit = 8388608', 'size_limit = true', 'size_limit'),
    ('notice = ["pinyin-data"]', 'notice = "pinyin-data"', 'notice'),
    ('license = "MIT AND Unicode-3.0"', 'license = ""', 'license'),
    ('build_target = "seed"', 'build_target = "../seed"', 'build_target'),
])
def test_registry_rejects_malformed_values(tmp_path, old, new, field):
    core = make_repo(tmp_path)
    patch(core / "dictionaries.toml", old, new)
    assert any(p.startswith("registry:") and field in p for p in problems_of(core))


def test_prerequisite_flags_do_not_satisfy_pack_checks(tmp_path):
    core = make_repo(tmp_path)
    makefile = core / "Makefile"
    patch(makefile, "seed: dirs", "decoy:\n\t@echo --license 'MIT AND Unicode-3.0' --vocab vocab-basic.tsv\n\nseed: dirs decoy")
    patch(makefile, ' --license "MIT AND Unicode-3.0"', '')
    patch(makefile, 'pack --vocab $(GEN)/vocab-basic.tsv', 'pack --vocab wrong.tsv')
    problems = problems_of(core)
    assert_fails(problems, 5, "--license")
    assert_fails(problems, 9, "vocab-basic.tsv")


def test_check4_uses_actual_notice_inputs(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "Makefile", "NOTICE-base.txt,$(NOTICE_SRCS_BASE)", "NOTICE-base.txt,pinyin-data")
    assert_fails(problems_of(core), 4, "NOTICE_SRCS_BASE")


def test_check1_existing_file_is_not_a_declared_target(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "dictionaries.toml", 'build_target = "lexicon-english"', 'build_target = "Makefile"')
    assert_fails(problems_of(core), 1, "Makefile' 在 core/Makefile 里不存在")


def test_check1_distinguishes_probe_failure(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "Makefile", "seed: dirs", "seed: dirs missing-prerequisite")
    problems = problems_of(core)
    assert_fails(problems, 1, "Make probe for 'seed' failed")
    assert not any("build_target 'seed'" in problem for problem in problems)


def test_check6_binds_limits_to_artifacts(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "Makefile", "base=$$(wc -c < $(OUT)/base.lx)", "base=$$(wc -c < $(OUT)/wrong.lx)")
    assert_fails(problems_of(core), 6, "comprehensive")


def test_check10_uses_real_base_wx_goal(tmp_path):
    core = tmp_path / "core"
    shutil.copytree(CORE_DIR / "assets/licenses", core / "assets/licenses")
    for name in ("Makefile", "dictionaries.toml", "tools/corpus/sources.toml"):
        _write(core / name, (CORE_DIR / name).read_text(encoding="utf-8"))
    assert problems_of(core) == []
    patch(core / "Makefile", "$(filter base-wx,$(MAKECMDGOALS))", "$(filter other-goal,$(MAKECMDGOALS))")
    assert_fails(problems_of(core), 10, "base-wx")


def test_check_policy_accepts_category_size_override():
    result = subprocess.run(
        ["make", "-C", str(CORE_DIR), "check-policy", "CATEGORY_SIZE_LIMIT=12582913"],
        capture_output=True, text=True,
    )
    assert result.returncode == 0, result.stdout + result.stderr


def test_check10_corpus_must_be_declared(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "Makefile", "seed: dirs", "counts:\n\ttool count --corpus data/lccc.txt --out data/counts/seed\n\nseed: dirs")
    patch(core / "Makefile", "pack --vocab $(GEN)/vocab-basic.tsv", "pack --counts data/counts/seed --vocab $(GEN)/vocab-basic.tsv")
    assert_fails(problems_of(core), 10, "lccc")


# --- check 1：build_target 存在 ------------------------------------------


def test_check1_missing_build_target(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "dictionaries.toml", 'build_target = "seed"', 'build_target = "no-such-target"')
    assert_fails(problems_of(core), 1, "no-such-target")


# --- check 2：sources ↔ sources.toml，许可相容 ----------------------------


def test_check2_source_missing_in_sources_toml(tmp_path):
    core = make_repo(tmp_path)
    sources = core / "tools/corpus/sources.toml"
    text = sources.read_text(encoding="utf-8")
    sources.write_text(text.split("[pinyin-data]")[0], encoding="utf-8")
    assert_fails(problems_of(core), 2, "pinyin-data")


def test_check2_source_without_license(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "tools/corpus/sources.toml", 'license = "MIT"\n\n[example-src]', "license = \"\"\n\n[example-src]")
    assert_fails(problems_of(core), 2, "缺 license 声明")


def test_check2_copyleft_source_needs_gpl_package(tmp_path):
    core = make_repo(tmp_path)
    # bundled 的 basic 收了一个 GPL 来源 → copyleft 来源与整包 MIT 不相容。
    patch(core / "dictionaries.toml", 'sources = ["pinyin-data"]', 'sources = ["pinyin-data", "example-src"]')
    assert_fails(problems_of(core), 2, "copyleft")


# --- check 3：许可材料齐备 ------------------------------------------------


def test_check3_missing_license_dir(tmp_path):
    core = make_repo(tmp_path)
    shutil.rmtree(core / "assets/licenses/pinyin-data")
    assert_fails(problems_of(core), 3, "pinyin-data")


def test_check3_dir_without_license_file(tmp_path):
    core = make_repo(tmp_path)
    (core / "assets/licenses/pinyin-data/LICENSE").unlink()
    assert_fails(problems_of(core), 3, "LICENSE*")


# --- check 4：NOTICE 源集合一致 -------------------------------------------


def test_check4_notice_sets_differ(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "Makefile", "NOTICE_SRCS_BASE := example-src pinyin-data", "NOTICE_SRCS_BASE := example-src")
    assert_fails(problems_of(core), 4, "NOTICE_SRCS_BASE")


# --- check 5：打包参数一致 ------------------------------------------------


def test_check5_license_mismatch(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "Makefile", '--license "MIT AND Unicode-3.0"', '--license "MIT"')
    assert_fails(problems_of(core), 5, "--license")


def test_check5_name_mismatch(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "Makefile", "--name basic", "--name seed")
    assert_fails(problems_of(core), 5, "--name")


def test_check5_out_filename_mismatch(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "Makefile", "--out $(OUT)/seed.lx", "--out $(OUT)/basic.lx")
    assert_fails(problems_of(core), 5, "--out")


def test_check5_min_count_mismatch(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "dictionaries.toml", "min_count = 0", "min_count = 3")
    assert_fails(problems_of(core), 5, "--min-category-count")


def test_check5_display_name_missing(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "Makefile", "--display-name 基础词库 ", "")
    assert_fails(problems_of(core), 5, "--display-name")


# --- check 6：体积门禁 ----------------------------------------------------


def test_check6_size_limit_missing_in_check_target(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "Makefile", "test $$seed -le 8388608", "test $$seed -le 1048576")
    assert_fails(problems_of(core), 6, "8388608")


# --- check 7：孤立来源 ----------------------------------------------------


def test_check7_orphan_source(tmp_path):
    core = make_repo(tmp_path)
    _write(
        core / "tools/corpus/sources.toml",
        SOURCES + '\n[orphan-src]\nkind = "git"\nurl = "https://example.invalid/x.git"\n'
        'revision = "deadbeef"\nfiles = []\nlicense = "MIT"\n',
    )
    assert_fails(problems_of(core), 7, "orphan-src")


def test_check7_orphan_license_dir(tmp_path):
    core = make_repo(tmp_path)
    _write(core / "assets/licenses/orphan/LICENSE", "MIT License\n")
    assert_fails(problems_of(core), 7, "orphan")


def test_check7_ignores_dir_without_license_file(tmp_path):
    """只有 SOURCE.md 的目录（shuangpin）不算孤立来源。"""
    core = make_repo(tmp_path)
    assert not [p for p in problems_of(core) if p.startswith("check7:")]


# --- check 8：delivery 与 license 相容 -------------------------------------


def test_check8_bundled_with_copyleft_license(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "dictionaries.toml", 'delivery = "migration"', 'delivery = "bundled"')
    patch(core / "dictionaries.toml", 'license = "MIT AND Unicode-3.0"', 'license = "GPL-3.0-only"')
    patch(core / "Makefile", '--license "MIT AND Unicode-3.0"', "--license GPL-3.0-only")
    assert_fails(problems_of(core), 8, "bundled")


def test_check8_bundled_with_copyleft_source(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "dictionaries.toml", 'delivery = "migration"', 'delivery = "bundled"')
    patch(core / "dictionaries.toml", 'sources = ["pinyin-data"]', 'sources = ["pinyin-data", "example-src"]')
    assert_fails(problems_of(core), 8, "bundled")


# --- check 9：分层接线（基线层 → 本层词表 → 打包） --------------------------


def test_check9_baseline_not_derived(tmp_path):
    """大而全词表没有从基线层词表派生 → 报错。"""
    core = make_repo(tmp_path)
    patch(
        core / "Makefile",
        "--add $(GEN)/vocab-basic.tsv",
        "--add $(GEN)/vocab-other.tsv",
    )
    assert_fails(problems_of(core), 9, "没有从基线层词表")


def test_check9_pack_uses_other_vocab(tmp_path):
    """打包目标没有用本层词表 → 报错。"""
    core = make_repo(tmp_path)
    patch(core / "Makefile", "--vocab $(GEN)/vocab-base.tsv", "--vocab $(GEN)/vocab-rime.tsv")
    assert_fails(problems_of(core), 9, "没有用本层词表")


def test_check9_lexicon_words_missing(tmp_path):
    """本层没有并入注册表声明的类别词表 → 报错。"""
    core = make_repo(tmp_path)
    patch(core / "Makefile", "--words $(GEN)/thuocl-words.tsv", "")
    assert_fails(problems_of(core), 9, "没有并入类别词表")


def test_check9_unknown_baseline(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "dictionaries.toml", 'vocab_baseline = "basic"', 'vocab_baseline = "nope"')
    assert_fails(problems_of(core), 9, "不是注册表里的词库")


def test_check9_vocab_file_not_produced(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "dictionaries.toml", 'vocab_file = "vocab-base.tsv"', 'vocab_file = "vocab-x.tsv"')
    assert_fails(problems_of(core), 9, "没有被生成")


def test_check9_merged_into_mismatch(tmp_path):
    core = make_repo(tmp_path)
    patch(
        core / "dictionaries.toml",
        'merged_into = ["comprehensive"]',
        "merged_into = []",
    )
    assert_fails(problems_of(core), 9, "merged_into")


def test_check9_baseline_cycle(tmp_path):
    core = make_repo(tmp_path)
    patch(core / "dictionaries.toml", 'vocab_file = "vocab-basic.tsv"', 'vocab_file = "vocab-basic.tsv"\nvocab_baseline = "comprehensive"')
    assert_fails(problems_of(core), 9, "成环")


def test_bigram_corpus_counts_only_for_packs_with_transitions():
    recipe = (
        "lx-build count --vocab v.tsv --corpus data/corpus/wiki.txt "
        "--bigram-corpus data/corpus/web.txt --out data/generated/counts/base"
    )
    assert _counts_sources(recipe) == {"base": {"wikipedia", "fineweb-2"}}
    assert _counts_sources(recipe, transitions=False) == {"base": {"wikipedia"}}
