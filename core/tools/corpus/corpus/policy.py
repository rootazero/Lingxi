"""词库策略校验：注册表 ↔ Makefile ↔ sources.toml ↔ 许可目录的一致性检查。

对应 `docs/governance/dictionary-management.md` §6.1 的 10 项检查。只用标准库
（tomllib + re + pathlib），不联网、不读 `data/` 下的构建产物。

失败时的修法一律是**改实现去对齐注册表**（`core/dictionaries.toml` 是唯一事实源），
不是反过来改注册表去对齐实现。

10 项检查：

1. `build_target` 在 `core/Makefile` 里是真实目标。
2. `sources` 在 `core/tools/corpus/sources.toml` 有块，且逐来源许可与整包许可相容。
3. `notice` 的每个 id 在 `core/assets/licenses/<id>/` 有目录且含 `LICENSE*` 文件。
4. `NOTICE_SRCS_*` 展开后的集合与注册表 `notice` 集合相等。
5. 打包目标里的 `--license` / `--name` / `--out` / `--min-category-count` 与注册表一致。
6. `size_limit` 出现在 `check` 目标的体积门禁里。
7. 孤立来源检出（`sources.toml` 与 `assets/licenses/` 双向）。
8. `delivery = "bundled"` 的词库不得含 copyleft 许可（GPL 数据禁进装机包）。
9. 分层接线：每层词表由基线层派生（`vocab_baseline`）、类别词来源一致（`lexicon_words`）、
   打包用本层词表（`vocab_file`）。
10. 语料来源声明：打包目标用了哪份语料统计出来的语言模型，注册表的 `sources` 与
    目标里的 `--source` 就必须声明那个来源（维基语料是 CC-BY-SA / GFDL，不能藏在
    纯宽松产物的 `--license` 后面）。
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
import tomllib
from dataclasses import dataclass
from pathlib import Path

# copyleft 许可关键词（大小写不敏感）。含这些词的许可视为 copyleft。
COPYLEFT_KEYWORDS = ("GPL", "AGPL", "LGPL", "SSPL")

# 生成词表的子命令；`vocab` 配方里只有这些命令会产出 .tsv 词表。
# `filter-vocab` 是增量筛选（`--vocab` 进、`--out` 出，只删行不改行序），领域层
# `vocab-domain.tsv` 就靠它从 `vocab-base.tsv` 派生，所以也算词表生成命令。
_VOCAB_COMMANDS = ("import-seed", "import-rime", "merge-vocab", "import-lexicon", "filter-vocab")

# 语料清洗产物 → sources.toml 里的来源 id。语言模型是语料的派生物，用了哪份语料
# 就必须在产物里声明哪个来源。
_CORPUS_SOURCES = {
    "wiki.txt": "wikipedia",
    "lccc.txt": "lccc",
    "web.txt": "fineweb-2",
}

# Makefile 里 `--source` 用的名字与 sources.toml 的块 id 不总是同一个字符串（历史命名）。
# 这里显式登记别名，不做字符串猜测：别名表之外的写法一律算未声明。
_SOURCE_ALIASES = {
    "wikipedia-zh": "wikipedia",
}


def _source_id(name: str) -> str:
    """把来源标识归一化成 sources.toml 的块 id。

    先查显式别名表（大小写敏感），再按小写匹配，最后兜底小写原样返回。
    别名表之外的写法一律算「未声明」——这是刻意的：宁可报错也不猜。
    """
    key = name.strip()
    if key in _SOURCE_ALIASES:
        return _SOURCE_ALIASES[key]
    lowered = key.lower()
    return _SOURCE_ALIASES.get(lowered, lowered)

# 词库 id → core/Makefile 里 NOTICE 源集合变量名。
NOTICE_VAR_BY_DICTIONARY = {
    "basic": "NOTICE_SRCS_SEED",
    "category": "NOTICE_SRCS_CATEGORY",
    "comprehensive": "NOTICE_SRCS_BASE",
    "domain": "NOTICE_SRCS_DOMAIN",
}

# 命令行参数 `--flag value` / `--flag=value`；value 可以是双引号或单引号包裹的。
_FLAG_RE = re.compile(
    r"--(?P<flag>[A-Za-z][A-Za-z0-9-]*)(?:[ \t]+|=)"
    r"(?:\"(?P<dq>[^\"]*)\"|'(?P<sq>[^']*)'|(?P<bare>\S+))"
)


def is_copyleft(license_str: str) -> bool:
    """许可串里是否含 copyleft 关键词（GPL / AGPL / LGPL / SSPL）。"""
    upper = (license_str or "").upper()
    return any(keyword in upper for keyword in COPYLEFT_KEYWORDS)


def _make(core_dir: Path, *args: str) -> subprocess.CompletedProcess[str]:
    env = {key: value for key, value in os.environ.items()
           if key not in {"MAKEFLAGS", "MAKEOVERRIDES", "MFLAGS", "GNUMAKEFLAGS",
                          "CATEGORY_SIZE_LIMIT", "DOMAIN_SIZE_LIMIT"}}
    env["LC_ALL"] = "C"
    return subprocess.run(
        ["make", "-s", "--no-print-directory", *args], cwd=core_dir,
        env=env, capture_output=True, text=True,
    )


def _build_probe(core_dir: Path, target: str) -> subprocess.CompletedProcess[str]:
    prerequisites = {
        "vocab": ("dirs", "download", "lexicon"),
        "counts": ("dirs", "corpus", "vocab"),
        "base-wx": ("dirs", "corpus", "vocab"),
        "check": ("check-policy", "check-nesting"),
    }.get(target, ("dirs", "counts", "lexicon-english"))
    args = [item for prerequisite in prerequisites for item in ("-o", prerequisite)]
    return _make(core_dir, "-n", "--debug=b", *args, "--", target)


def _own_recipe(output: str, target: str) -> str:
    # GNU Make brackets each target's expanded commands with these debug records.
    quoted = rf"[`']{re.escape(target)}'"
    match = re.search(rf"^ *Must remake target {quoted}\.\n(.*?)"
                      rf"^ *Successfully remade target file {quoted}\.", output, re.M | re.S)
    return match[1] if match else ""


def _pack_flags(recipe: str) -> dict[str, list[str]]:
    packs = [line for line in _logical_lines(recipe)
             if re.match(r"^(?:cargo run .* -p lx-build --|lx-build) pack(?:\s|$)", line)]
    return _flags(packs[0]) if len(packs) == 1 else {}


def _size_limits(recipe: str) -> dict[str, int]:
    artifacts = dict(re.findall(r'\b(\w+)=\$\(wc -c < ([^\s)]+)\)', recipe))
    limits: dict[str, int] = {}
    for var, limit in re.findall(r'test \$([\w]+) -le (\d+) \|\| \{[^;]*; exit 1;', recipe):
        if var in artifacts:
            file = Path(artifacts[var]).name
            limits[file] = min(limits.get(file, int(limit)), int(limit))
    return limits


def _flags(text: str) -> dict[str, list[str]]:
    """从文本里抽出 `--flag value` 形式的参数；同名参数保留全部取值。"""
    found: dict[str, list[str]] = {}
    for match in _FLAG_RE.finditer(text.replace("\\\n", " ")):
        flag = match.group("flag")
        value = match.group("dq")
        if value is None:
            value = match.group("sq")
        if value is None:
            value = match.group("bare") or ""
        found.setdefault(flag, []).append(value)
    return found


def _as_int(value: object, default: int = 0) -> int:
    try:
        return int(str(value).strip())
    except (TypeError, ValueError):
        return default


@dataclass
class Entry:
    """注册表里的一条词库（dictionary）或数据资产（asset）。"""

    kind: str
    fields: dict[str, object]

    @property
    def id(self) -> str:
        return str(self.fields.get("id", ""))

    @property
    def license(self) -> str:
        return str(self.fields.get("license", "") or "")

    @property
    def delivery(self) -> str:
        return str(self.fields.get("delivery", "") or "")

    @property
    def build_target(self) -> str:
        return str(self.fields.get("build_target", "") or "")

    @property
    def sources(self) -> list[str]:
        return [str(item) for item in (self.fields.get("sources") or [])]

    @property
    def notice(self) -> list[str]:
        return [str(item) for item in (self.fields.get("notice") or [])]

    @property
    def merged_into(self) -> list[str]:
        return [str(item) for item in (self.fields.get("merged_into") or [])]

    @property
    def vocab_file(self) -> str:
        """本层词表文件名（如 vocab-basic.tsv）；空 = 本层不参与词表分层。"""
        return str(self.fields.get("vocab_file", "") or "")

    @property
    def vocab_baseline(self) -> str:
        """基线层 id：本层词表必须在基线层词表之上扩充。"""
        return str(self.fields.get("vocab_baseline", "") or "")

    @property
    def lexicon_words(self) -> str:
        """本层并入的类别词表文件名（如 thuocl-words.tsv）；空 = 本层不并类别词。"""
        return str(self.fields.get("lexicon_words", "") or "")


ALLOWED_DELIVERIES = frozenset({"migration", "download", "artifact", "asset", "bundled"})


@dataclass
class Registry:
    """Validated structured view of the dictionary registry."""

    entries: list[Entry]

    @property
    def dictionaries(self) -> list[Entry]:
        return [entry for entry in self.entries if entry.kind == "dictionary"]


def _invalid_fields(entry: Entry) -> list[str]:
    fields = entry.fields
    invalid = []
    for name in ("id", "license", "delivery", "file", "display_name", "description",
                 "build_target", "vocab_file", "vocab_baseline", "lexicon_words"):
        if name in fields and not isinstance(fields[name], str):
            invalid.append(name)
    for name in ("sources", "notice", "merged_into"):
        values = fields.get(name, [])
        if not isinstance(values, list) or any(
            not isinstance(value, str) or not re.fullmatch(r"[\w.-]+", value) or value in {".", ".."}
            for value in values
        ):
            invalid.append(name)
    for name in ("size_limit", "min_count"):
        value = fields.get(name, 0)
        if type(value) is not int or value < 0:
            invalid.append(name)
    return invalid


def _load_registry(path: Path) -> tuple[Registry | None, list[str]]:
    try:
        data = tomllib.loads(path.read_text(encoding="utf-8"))
    except (OSError, tomllib.TOMLDecodeError) as exc:
        return None, [f"registry: 无法解析 {path}: {exc}"]

    for kind in ("dictionary", "asset"):
        blocks = data.get(kind, [])
        if not isinstance(blocks, list) or any(not isinstance(item, dict) for item in blocks):
            return None, [f"registry: {kind} must be an array of tables"]
    entries = [Entry(kind, item) for kind in ("dictionary", "asset") for item in data.get(kind, [])]
    problems: list[str] = []
    seen: set[str] = set()
    for entry in entries:
        invalid = _invalid_fields(entry)
        if invalid:
            problems.extend(f"registry: {entry.fields.get('id', entry.kind)!r} invalid {name}" for name in invalid)
            continue
        if not entry.id:
            problems.append(f"registry: {entry.kind} 缺少 id")
        elif entry.id in seen:
            problems.append(f"registry: duplicate id '{entry.id}'")
        seen.add(entry.id)
        if entry.delivery not in ALLOWED_DELIVERIES:
            problems.append(
                f"registry: {entry.id} 的 delivery '{entry.delivery}' 无效；"
                f"允许值为 {sorted(ALLOWED_DELIVERIES)}"
            )
        if not entry.license.strip():
            problems.append(f"registry: {entry.id} 缺少 license")
        if not entry.notice:
            problems.append(f"registry: {entry.id} 缺少 notice")
        if not entry.build_target:
            problems.append(f"check1: {entry.id} 没有 build_target")
        elif not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", entry.build_target):
            problems.append(f"registry: {entry.id} invalid build_target")
        if ((entry.kind == "asset") != (entry.delivery == "asset")
                or (entry.id == "category" and entry.delivery != "artifact")):
            problems.append(f"registry: {entry.id} delivery conflicts with artifact/runtime mapping")
    return Registry(entries), problems


def _logical_lines(recipe: str) -> list[str]:
    """把 Makefile 配方的续行（行尾反斜杠）拼成一条条逻辑命令行。"""
    joined = recipe.replace("\\\n", " ")
    return [line.strip() for line in joined.splitlines() if line.strip()]


def _vocab_derivation(recipe: str) -> dict[str, dict[str, set[str]]]:
    """解析词表生成配方，得到「产物词表文件 → {输入词表文件, 类别词表文件}」。

    只认 `import-seed` / `import-rime` / `merge-vocab` / `import-lexicon` / `filter-vocab`
    五条命令；它们的 --out 是产物，--vocab / --base / --add 是输入，--words 是并入的类别词表。
    `filter-vocab` 没有类别词表参数，只会贡献 inputs，这正是领域层「只从基线层筛词」的形状。
    """
    graph: dict[str, dict[str, set[str]]] = {}
    for line in _logical_lines(recipe):
        if not any(command in line for command in _VOCAB_COMMANDS):
            continue
        flags = _flags(line)
        inputs: set[str] = set()
        for flag in ("vocab", "base", "add"):
            inputs.update(Path(value).name for value in flags.get(flag, []))
        words = {Path(value).name for value in flags.get("words", [])}
        for out in flags.get("out", []):
            slot = graph.setdefault(Path(out).name, {"inputs": set(), "words": set()})
            slot["inputs"].update(inputs)
            slot["words"].update(words)
    return graph


def _counts_sources(recipe: str, *, transitions: bool = True) -> dict[str, set[str]]:

    """解析 counts 配方，得到「计数字典目录 → 语料来源 id 集合」。
    `count --vocab X --corpus <语料> --out <目录>`：目录名是 key，语料来源是 value。
    语料文件不认识时不猜（映射表在 `_CORPUS_SOURCES`）。
    `--bigram-corpus` 只进词间转移：`transitions=False` 时不计，给不装语言模型
    （`--max-successors 0`）的产物用。
    """
    result: dict[str, set[str]] = {}
    for line in _logical_lines(recipe):
        if line.startswith('if [ -n "" ]; then '):
            continue
        if " count " not in f" {line} ":
            continue
        flags = _flags(line)
        corpora = {Path(value).name for value in flags.get("corpus", [])}
        if transitions:
            corpora.update(Path(value).name for value in flags.get("bigram-corpus", []))
        sources = {_CORPUS_SOURCES[name] for name in corpora if name in _CORPUS_SOURCES}
        for out in flags.get("out", []):
            result.setdefault(Path(out).name, set()).update(sources)
    return result


def _transitive_inputs(graph: dict[str, dict[str, set[str]]], start: str) -> set[str]:
    """start 这个文件的全部传递输入（不含 start 本身）。"""
    seen: set[str] = set()
    stack = list(graph.get(start, {}).get("inputs", set()))
    while stack:
        current = stack.pop()
        if current in seen:
            continue
        seen.add(current)
        stack.extend(graph.get(current, {}).get("inputs", set()))
    return seen


def _license_files(directory: Path) -> bool:
    """目录里是否至少有一个文件名以 LICENSE 开头的文件。"""
    try:
        return any(
            child.is_file() and child.name.startswith("LICENSE") for child in directory.iterdir()
        )
    except OSError:
        return False


def check_policy(core_dir: Path) -> list[str]:
    """跑完 10 项检查，返回问题列表；空列表 = 全绿。"""
    return _check_policy(core_dir)[0]


def _check_policy(core_dir: Path) -> tuple[list[str], Registry | None]:
    core_dir = Path(core_dir)
    problems: list[str] = []

    registry_path = core_dir / "dictionaries.toml"
    makefile_path = core_dir / "Makefile"
    sources_path = core_dir / "tools/corpus/sources.toml"
    licenses_dir = core_dir / "assets/licenses"

    for path in (registry_path, makefile_path, sources_path):
        if not path.is_file():
            problems.append(f"input: 缺少文件 {path}")
    if not licenses_dir.is_dir():
        problems.append(f"input: 缺少目录 {licenses_dir}")
    if problems:
        return problems, None

    registry, registry_problems = _load_registry(registry_path)
    if registry_problems:
        return registry_problems, None
    assert registry is not None
    entries = registry.entries
    probe_targets = {"vocab", "counts", "check"} | {entry.build_target for entry in entries}
    if "base-wx" in probe_targets:
        probe_targets.add("check-wx")
    try:
        database = _make(core_dir, "-np", "-o", "Makefile", "--", "Makefile")
        if database.returncode:
            return [f"check1: Make target declaration probe failed: {database.stderr.strip()}"], registry
        files = database.stdout.partition("# Files\n")[2].partition("# Finished Make data base")[0]
        declared = {match[2] for match in re.finditer(r"^(# Not a target:\n)?([\w.-]+):", files, re.M)
                    if match[1] is None}
        probes = {target: _build_probe(core_dir, target) for target in sorted(probe_targets & declared)}
    except OSError as exc:
        return [f"check1: Make probe failed: {exc}"], registry
    recipes = {target: _own_recipe(probe.stdout, target) for target, probe in probes.items()}
    packs = {target: _pack_flags(recipe) for target, recipe in recipes.items()}
    for target, probe in probes.items():
        if probe.returncode:
            problems.append(f"check1: Make probe for '{target}' failed: {probe.stderr.strip()}")
    source_data = tomllib.loads(sources_path.read_text(encoding="utf-8"))
    source_licenses = {
        name: str((block or {}).get("license", "") or "")
        for name, block in source_data.items()
        if isinstance(block, dict)
    }

    dictionaries = registry.dictionaries

    # --- check 1: build_target 必须是真实目标 -------------------------------
    for entry in entries:
        target = entry.build_target
        if not target:
            problems.append(f"check1: {entry.id} 没有 build_target")
        elif target not in declared:
            problems.append(
                f"check1: {entry.id} 的 build_target '{target}' 在 core/Makefile 里不存在"
            )

    # --- check 2: sources ↔ sources.toml，许可相容 --------------------------
    for entry in entries:
        for source in entry.sources:
            if source not in source_licenses:
                problems.append(
                    f"check2: {entry.id} 的来源 {source} 在 core/tools/corpus/sources.toml "
                    f"里没有 [{source}] 块"
                )
                continue
            source_license = source_licenses[source].strip()
            if not source_license:
                problems.append(
                    f"check2: {entry.id} 的来源 {source} 在 sources.toml 里缺 license 声明"
                    f"（无许可声明即拒绝）"
                )
                continue
            if is_copyleft(source_license) and "GPL" not in entry.license.upper():
                problems.append(
                    f"check2: {entry.id} 的来源 {source} 许可 '{source_license}' 是 copyleft，"
                    f"但整包 license '{entry.license}' 不是 GPL 系"
                )

    # --- check 3: 许可材料齐备 ---------------------------------------------
    for entry in entries:
        for source in entry.notice:
            directory = licenses_dir / source
            if not directory.is_dir():
                problems.append(
                    f"check3: {entry.id} 缺少许可材料目录 core/assets/licenses/{source}/"
                )
            elif not _license_files(directory):
                problems.append(
                    f"check3: {entry.id} 缺少许可材料 core/assets/licenses/{source}/LICENSE*"
                )

    # --- check 4: NOTICE 源集合一致 ----------------------------------------
    for entry in dictionaries:
        var = NOTICE_VAR_BY_DICTIONARY.get(
            entry.id, "NOTICE_SRCS_" + entry.build_target.upper().replace("-", "_")
        )
        recipe = recipes.get(entry.build_target, "")
        notice_paths = packs.get(entry.build_target, {}).get("notice", [])
        inputs = [sources for sources, path in re.findall(
            r'(?m)^\s*for src in ([^;]*); do .*?for f in \S+/\$src/LICENSE\*; do .*?cat "\$f" >> (\S+?);',
            recipe.replace("\\\n", " "),
        ) if path in notice_paths]
        in_makefile = set(inputs[0].split()) if len(inputs) == 1 else set()
        in_registry = set(entry.notice)
        if in_makefile != in_registry:
            only_registry = sorted(in_registry - in_makefile)
            only_makefile = sorted(in_makefile - in_registry)
            problems.append(
                f"check4: {entry.id} 的 notice 集合与 Makefile 的 {var} 不一致"
                f"（注册表多 {only_registry}，Makefile 多 {only_makefile}）"
            )

    # --- check 5: 打包参数一致 ---------------------------------------------
    for entry in dictionaries:
        target = entry.build_target
        flags = packs.get(target, {})

        expected = entry.license
        licenses = flags.get("license", [])
        if not licenses:
            problems.append(f"check5: {entry.id} 的目标 {target} 缺少 --license")
        elif expected not in licenses:
            problems.append(
                f"check5: {entry.id} 的 --license 与注册表不一致："
                f"Makefile '{licenses[0]}' vs 注册表 '{expected}'"
            )

        names = flags.get("name", [])
        if not names:
            problems.append(f"check5: {entry.id} 的目标 {target} 缺少 --name")
        elif entry.id not in names:
            problems.append(
                f"check5: {entry.id} 的 --name 与注册表不一致："
                f"Makefile '{names[0]}' vs 注册表 '{entry.id}'"
            )

        outs = flags.get("out", [])
        expected_file = str(entry.fields.get("file", "") or "")
        if not outs:
            problems.append(f"check5: {entry.id} 的目标 {target} 缺少 --out")
        else:
            produced = {Path(value).name for value in outs}
            if expected_file not in produced:
                problems.append(
                    f"check5: {entry.id} 的 --out 文件名与注册表不一致："
                    f"Makefile {sorted(produced)} vs 注册表 '{expected_file}'"
                )

        min_count = _as_int(entry.fields.get("min_count", 0))
        min_counts = flags.get("min-category-count", [])
        if not min_counts:
            if min_count != 0:
                problems.append(
                    f"check5: {entry.id} 的目标 {target} 缺少 --min-category-count"
                    f"（注册表 min_count = {min_count}）"
                )
        elif str(min_count) not in min_counts:
            problems.append(
                f"check5: {entry.id} 的 --min-category-count 与注册表不一致："
                f"Makefile '{min_counts[0]}' vs 注册表 '{min_count}'"
            )

        for flag, field in (("display-name", "display_name"), ("description", "description")):
            value = str(entry.fields.get(field, "") or "")
            if value and flag not in flags:
                problems.append(
                    f"check5: {entry.id} 的目标 {target} 缺少 --{flag}"
                    f"（注册表 {field} = '{value}'）"
                )

    # --- check 6: 体积门禁存在且数值一致 ------------------------------------
    limits = {target: _size_limits(recipes.get(target, "")) for target in ("check", "check-wx")}
    for entry in dictionaries:
        limit = _as_int(entry.fields.get("size_limit", 0))
        if limit <= 0:
            continue
        gate = "check-wx" if entry.build_target == "base-wx" else "check"
        if limits[gate].get(entry.fields.get("file")) != limit:
            problems.append(
                f"check6: {entry.id} 的 size_limit {limit} 在 core/Makefile 的 {gate} 目标里找不到"
            )

    # --- check 7: 孤立来源 --------------------------------------------------
    referenced: set[str] = set()
    for entry in entries:
        referenced.update(entry.sources)
        referenced.update(entry.notice)
    for name in sorted(source_licenses):
        if name not in referenced:
            problems.append(
                f"check7: 孤立来源 {name}：core/tools/corpus/sources.toml 里有，"
                f"但没有任何注册表条目引用"
            )
    if licenses_dir.is_dir():
        for child in sorted(licenses_dir.iterdir()):
            if not child.is_dir() or not _license_files(child):
                continue  # 只有 SOURCE.md 的目录（如 shuangpin）不算孤立
            if child.name not in referenced:
                problems.append(
                    f"check7: 孤立许可目录 core/assets/licenses/{child.name}/："
                    f"含 LICENSE 文件但没被任何注册表条目的 notice 引用"
                )

    # --- check 8: delivery 与 license 相容 ----------------------------------
    for entry in entries:
        if entry.delivery != "bundled":
            continue
        if is_copyleft(entry.license):
            problems.append(
                f"check8: {entry.id} 是 bundled（随安装包分发），整包 license "
                f"'{entry.license}' 含 copyleft —— GPL 数据禁止进装机包（红线）"
            )
        for source in entry.sources:
            source_license = source_licenses.get(source, "")
            if source_license and is_copyleft(source_license):
                problems.append(
                    f"check8: {entry.id} 是 bundled，来源 {source} 的 license "
                    f"'{source_license}' 含 copyleft —— GPL 数据禁止进装机包（红线）"
                )

    # --- check 9: 分层接线（基线层 → 本层词表 → 打包） -----------------------
    derivation = _vocab_derivation(recipes.get("vocab", ""))
    by_id = {entry.id: entry for entry in dictionaries}
    for entry in dictionaries:
        baseline_id = entry.vocab_baseline
        if baseline_id:
            baseline = by_id.get(baseline_id)
            if baseline is None:
                problems.append(
                    f"check9: {entry.id} 的 vocab_baseline '{baseline_id}' 不是注册表里的词库"
                )
            else:
                if entry.id not in baseline.merged_into:
                    problems.append(
                        f"check9: {baseline_id} 的 merged_into 里没有 {entry.id}，"
                        f"但 {entry.id} 声明以 {baseline_id} 为基线层"
                    )
                if not baseline.vocab_file:
                    problems.append(
                        f"check9: {entry.id} 以 {baseline_id} 为基线层，"
                        f"但 {baseline_id} 没有声明 vocab_file"
                    )
                elif entry.vocab_file:
                    inputs = _transitive_inputs(derivation, entry.vocab_file)
                    if baseline.vocab_file not in inputs:
                        problems.append(
                            f"check9: {entry.id} 的词表 {entry.vocab_file} 没有从基线层词表 "
                            f"{baseline.vocab_file} 派生（Makefile 的 vocab 配方里找不到这条依赖）"
                        )
        if entry.vocab_file:
            if entry.vocab_file not in derivation:
                problems.append(
                    f"check9: {entry.id} 的词表 {entry.vocab_file} 在 Makefile 的 vocab 配方里"
                    f"没有被生成"
                )
            target = entry.build_target
            pack_vocabs = {
                Path(value).name for value in packs.get(target, {}).get("vocab", [])
            }
            if entry.vocab_file not in pack_vocabs:
                problems.append(
                    f"check9: {entry.id} 的目标 {target} 没有用本层词表 {entry.vocab_file} 打包"
                    f"（Makefile 里是 {sorted(pack_vocabs) or '无'}）"
                )
        if entry.lexicon_words:
            if entry.vocab_file:
                words = derivation.get(entry.vocab_file, {}).get("words", set())
                if entry.lexicon_words not in words:
                    problems.append(
                        f"check9: {entry.id} 的词表 {entry.vocab_file} 没有并入类别词表 "
                        f"{entry.lexicon_words}（vocab 配方里是 {sorted(words) or '无'}）"
                    )
    for entry in dictionaries:
        baseline_id = entry.vocab_baseline
        seen = {entry.id}
        while baseline_id:
            if baseline_id in seen:
                problems.append(f"check9: 词库基线关系成环：{entry.id} → {baseline_id}")
                break
            seen.add(baseline_id)
            baseline = by_id.get(baseline_id)
            baseline_id = baseline.vocab_baseline if baseline else ""

    # --- check 10: 语料来源声明（用了哪份语料，产物就得声明哪个来源） ---------
    counts_sources = _counts_sources(recipes.get("counts", ""))
    unigram_sources = _counts_sources(recipes.get("counts", ""), transitions=False)
    if "base-wx" in probes:
        wx_counts = _own_recipe(probes["base-wx"].stdout, "counts")
        wx_counts_sources = _counts_sources(wx_counts)
    else:
        wx_counts_sources = {}
    for entry in entries:
        target = entry.build_target
        flags = packs.get(target, {})
        declared = {_source_id(source) for source in entry.sources}
        makefile_sources = {
            _source_id(value.split("=", 1)[0]) for value in flags.get("source", [])
        }
        for counts_dir in flags.get("counts", []):
            name = Path(counts_dir).name
            if target == "base-wx":
                used = wx_counts_sources.get(name)
            elif flags.get("max-successors") == ["0"]:
                used = unigram_sources.get(name)
            else:
                used = counts_sources.get(name)
            if used is None:
                problems.append(
                    f"check10: {entry.id} 的目标 {target} 用了 {counts_dir}，"
                    f"但 Makefile 的 counts 配方里找不到这个计数字典"
                )
                continue
            for source in sorted(used):
                if source not in declared:
                    problems.append(
                        f"check10: {entry.id} 的语言模型来自 {source}（{name}），"
                        f"但注册表的 sources 里没有声明它"
                    )
                if source not in makefile_sources:
                    problems.append(
                        f"check10: {entry.id} 的目标 {target} 用了 {name}（语料 {source}），"
                        f"但 --source 里没有声明这个来源"
                    )

    return problems, registry


def main(argv: list[str] | None = None) -> int:
    """命令行入口：打印问题到 stderr，全绿时打印一行 OK。返回 0（绿）/ 1（红）。"""
    parser = argparse.ArgumentParser(prog="check-policy", description="词库策略一致性检查")
    parser.add_argument(
        "--core-dir",
        type=Path,
        default=None,
        help="core/ 目录（默认按本模块位置推导）",
    )
    args = parser.parse_args(argv)

    core_dir = args.core_dir if args.core_dir is not None else Path(__file__).resolve().parents[3]
    problems, registry = _check_policy(core_dir)

    if problems:
        for problem in problems:
            print(problem, file=sys.stderr)
        print(
            f"check-policy: FAILED ({len(problems)} problems)",
            file=sys.stderr,
        )
        return 1

    assert registry is not None
    dictionaries = len(registry.dictionaries)
    assets = len(registry.entries) - dictionaries
    print(
        f"check-policy: OK (10 checks, {dictionaries} dictionaries + {assets} asset"
        f"{'s' if assets != 1 else ''})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
