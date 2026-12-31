"""Offline, source-scoped discovery and export of eligible model inputs."""

from __future__ import annotations

import hashlib
import json
import re
import tomllib
import unicodedata
from collections import Counter, defaultdict
from collections.abc import Iterable, Iterator
from dataclasses import dataclass, field
from itertools import groupby
from pathlib import Path
from tempfile import TemporaryDirectory

import pyarrow.parquet as pq

from corpus.accuracy_matrix import freeze
from corpus.clean import SPLIT, is_good, iter_lccc_texts, opencc_t2s
from corpus.heldout import NON_CJK, clauses, is_heldout
from corpus.lexicon.common import MAX_SYLLABLES
from corpus.lexicon.extensions import write_rows

REGISTRY = Path(__file__).resolve().parents[2] / "sources.toml"
PURPOSES = ("discovery", "training", "weights")
EXCLUDED = ("lccc_base_valid.jsonl.gz", "lccc_base_test.jsonl.gz")


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def approved(source: str, purpose: str) -> bool:
    entry = SOURCES.get(source, {})
    audit = entry.get("accuracy", {})
    return bool(
        purpose in PURPOSES
        and audit.get("license")
        and audit.get("attribution")
        and entry.get("revision")
        and audit.get("revision") == entry["revision"]
        and audit.get(purpose) is True
    )


SOURCES = tomllib.loads(REGISTRY.read_text(encoding="utf-8"))


def verify_inputs(data: Path) -> dict:
    hashes = {}
    if not approved("wikipedia", "discovery"):
        raise ValueError("unapproved discovery source: wikipedia")
    for source, files in (("wikipedia", SOURCES["wikipedia"]["files"]), ("lccc", EXCLUDED)):
        entry = SOURCES[source]
        if not files or set(files) != set(entry["sha256"]) or not set(files) <= set(entry["files"]):
            raise ValueError(f"unexpected {source} files")
        for name in files:
            path = Path("raw", source, name)
            hashes[str(path)] = actual = digest(data / path)
            if entry["sha256"].get(name) != actual:
                raise ValueError(f"sha256 mismatch: {path}")
    pins = SOURCES["pinyin-data"]["accuracy_inputs"]
    for source in ("wiki", "lccc"):
        for ext in ("tsv", "txt"):
            path = f"corpus/heldout-{source}.{ext}"
            hashes[path] = digest(data / path)
            if hashes[path] != pins[Path(path).name]:
                raise ValueError(f"sha256 mismatch: {path}")
    for kind in ("basic", "base"):
        path = f"generated/vocab-{kind}.tsv"
        hashes[path] = digest(data / path)
        if hashes[path] != pins["vocab_" + kind]:
            raise ValueError(f"sha256 mismatch: {path}")
    return hashes


def normalized(text: str) -> str:
    return NON_CJK.sub("", unicodedata.normalize("NFKC", text))


class Exclusions:
    """Match whole reserved documents and embedded held-out Chinese clauses."""

    def __init__(self, rows: list[dict], frozen: dict):
        if freeze(rows, frozen["seed"]) != frozen:
            raise ValueError("frozen samples mismatch")
        self.documents = {row["document_sha256"] for row in rows}
        self.groups = {row["cluster_id"] for row in frozen["samples"]}
        self.exact = set()
        self.prefixes = defaultdict(set)
        self.acceptance = {normalized(row["text"]) for row in rows if row["split"] == "acceptance"}
        self.acceptance.discard("")

    def add(self, text: str):
        key = normalized(text)
        if key:
            self.exact.add(key)
        if len(key) >= 4:
            self.prefixes[key[:4]].add(key)

    def overlaps(self, key: str) -> bool:
        for i in range(len(key) - 3):
            matches = self.prefixes.get(key[i : i + 4])
            if matches and any(key.startswith(word, i) for word in matches):
                return True
        return False


def load_exclusions(data, rows, frozen, simplify):
    blocked = Exclusions(rows, frozen)
    for label in tuple(blocked.acceptance):
        blocked.acceptance.add(normalized(simplify(label)))
    for path in [data / "raw/lccc" / name for name in EXCLUDED]:
        for utterance in iter_lccc_texts([path], None):
            text = simplify(utterance)
            blocked.add(text)
            for piece in SPLIT.split(text):
                blocked.add(piece)
    for source in ("wiki", "lccc"):
        for ext in ("txt", "tsv"):
            with (data / f"corpus/heldout-{source}.{ext}").open(encoding="utf-8") as stream:
                count = 0
                for line in stream:
                    text = line.split("\t")[0].strip()
                    if not text:
                        raise ValueError("invalid heldout row")
                    blocked.add(simplify(text))
                    count += 1
                if not count:
                    raise ValueError("empty heldout file")
    return blocked


def raw_documents(data: Path) -> Iterator[tuple[str, str]]:
    for name in SOURCES["wikipedia"]["files"]:
        if not Path(name).name.startswith("train-"):
            raise ValueError("unexpected Wikipedia split")
        path = data / "raw/wikipedia" / name
        for batch in pq.ParquetFile(path).iter_batches(columns=["id", "text"], batch_size=1024):
            yield from zip(batch.column("id").to_pylist(), batch.column("text").to_pylist())


def eligible(documents, simplify, blocked, stats, *, titles=None):
    source = "wikipedia"
    seen_ids, seen = set(), set()
    if {source, SOURCES[source]["repo"]} & blocked.groups:
        raise ValueError("frozen source group")
    for id_, text in documents:
        stats["documents"] += 1
        if id_ in seen_ids:
            stats["duplicate_ids"] += 1
            continue
        seen_ids.add(id_)
        if (
            hashlib.sha256(text.encode()).hexdigest() in blocked.documents
            or f"{source}:{id_}" in blocked.groups
            or f"{SOURCES[source]['repo']}:{id_}" in blocked.groups
        ):
            stats["frozen"] += 1
            continue
        simplified = simplify(text).replace("\t", " ")
        if blocked.acceptance and any(word in normalized(simplified) for word in blocked.acceptance):
            stats["frozen"] += 1
            continue
        spans = title_spans(simplified)
        offset = 0
        lines = []
        for raw in SPLIT.split(simplified):
            start = offset + len(raw) - len(raw.lstrip())
            offset += len(raw) + 1
            piece = raw.strip()
            if not piece:
                continue
            key = normalized(piece)
            good = is_good(piece)
            if (
                (good and is_heldout(piece))
                or (key in blocked.exact and len(key) >= 4)
                or any(c in blocked.exact for c in clauses(piece))
            ):
                stats["overlap"] += 1
                break
            # Mixed-language titles and names often fail the sentence CJK ratio.
            if good or (2 <= len(key) and len(piece) <= 200):
                if key in blocked.exact or blocked.overlaps(key) or (not good and is_heldout(piece)):
                    stats["embedded"] += 1
                    continue
                lines.append((hashlib.blake2b(key.encode(), digest_size=16).digest(), start, piece))
        else:
            kept = []
            for key, start, piece in lines:
                if key in seen:
                    stats["duplicate_sentences"] += 1
                else:
                    seen.add(key)
                    kept.append((start, piece))
            if kept:
                stats["retained"] += 1
                stats["sentences"] += len(kept)
                if titles is not None and spans:
                    projected = list(project_titles(spans, kept))
                    if projected:
                        titles[id_] = projected
                yield id_, "\n".join(piece for _, piece in kept)


def prepare(data, samples, manifest, directory):
    inputs = verify_inputs(data)
    frozen = json.loads(manifest.read_text(encoding="utf-8"))
    simplify = opencc_t2s()
    blocked = load_exclusions(data, json.loads(samples.read_text(encoding="utf-8")), frozen, simplify)
    audit = {
        "input_sha256": inputs,
        "freeze": frozen["sha256"],
        "sources": {},
        "registry_sha256": digest(REGISTRY),
        "normalization": "OpenCC 1.4.2 t2s, NFKC Han deduplication",
        "script_sha256": digest(Path(__file__)),
        "readings": {name: SOURCES[name]["revision"] for name in ("pinyin-data", "phrase-pinyin-data")},
        "training_columns": ["raw_document_id", "sentence"],
        "dictionary_columns": ["text", "reading", "unit_weight"],
    }
    stats = Counter()
    entry = SOURCES["wikipedia"]
    training = approved("wikipedia", "training")
    name = "train-wikipedia.tsv" if training else "wikipedia.tmp"
    audit["sources"]["lccc"] = {
        **SOURCES["lccc"]["accuracy"],
        "repo": SOURCES["lccc"]["repo"],
        "excluded_splits": list(EXCLUDED),
        "training_file": None,
    }
    audit["sources"]["wikipedia"] = {
        **entry["accuracy"],
        "repo": entry["repo"],
        "files": entry["files"],
        "training_file": name if training else None,
        "stats": stats,
    }
    titles = {}
    with (directory / name).open("w", encoding="utf-8") as stream:
        for id_, text in eligible(raw_documents(data), simplify, blocked, stats, titles=titles):
            for sentence in text.split("\n"):
                stream.write(f"{id_}\t{sentence}\n")
    print("wikipedia", dict(stats), flush=True)
    return audit, titles


# Use concrete forms only. Generic categories and short surname fragments
# do not reliably distinguish people from subjects, places or occupations.
WORK = re.compile(
    "手稿|文稿|书稿|遗稿|文集|全集|诗集|画集|选集|书信|日记|传记|自传|回忆录|协奏曲|奏鸣曲|交响曲"
)
TITLE_CLOSE = {"《": "》", "〈": "〉"}
TITLE_MARK = re.compile(r"[《》〈〉]")
# In prose, require a break or a grammatical link (attributive 的, conjunctive 而).
# Other continuations may extend the type into a compound or numbered title.
WORK_END = re.compile(r"[\s，,、。；;：:！？!?（()）“”‘’的而]|$")
NAME = re.compile(r"(?<=[㐀-䶿一-鿿])·([㐀-䶿一-鿿]{3,6})(?=[（(，,、。；：）)\s]|$)")
# A following predicate or function word is evidence of a broken name boundary.
TRAILING = re.compile(r"(?:[在的于其与是由将曾和为后]|导演|执导|主演|电影)$")


@dataclass
class Mentions:
    raw: int = 0
    nested: int = 0
    documents: set[str] = field(default_factory=set)
    standalone: set[str] = field(default_factory=set)
    related: set[str] = field(default_factory=set)

    def record(self, doc, nested=False, count=1):
        self.raw += count
        self.documents.add(doc)
        if nested:
            self.nested += count
        else:
            self.standalone.add(doc)


def unique_documents(documents):
    ids, seen = set(), set()
    for doc, text in documents:
        if not doc or not text or doc in ids:
            continue
        ids.add(doc)
        key = hashlib.blake2b(normalized(text).encode(), digest_size=16).digest()
        if key not in seen:
            seen.add(key)
            yield doc, text


def title_spans(text):
    # Pair on the original document, before sentence filtering can remove
    # either delimiter. Only unmatched openers expire at a sentence break.
    stack = []
    spans = []
    for mark in TITLE_MARK.finditer(text):
        if mark[0] in TITLE_CLOSE:
            stack.append((len(spans), TITLE_CLOSE[mark[0]]))
            spans.append((mark.start(), len(text), False))
        elif stack and stack[-1][1] == mark[0]:
            index, _ = stack.pop()
            spans[index] = (spans[index][0], mark.end(), True)
    stop = 0
    for index, _ in stack:
        start = spans[index][0]
        if start >= stop:
            boundary = SPLIT.search(text, start)
            stop = boundary.start() if boundary else len(text)
        spans[index] = (start, stop, False)
    return spans


def project_titles(spans, kept):
    # Map original offsets into the newline-joined export. A clipped title
    # still contains nested mentions, but can never prove a complete work.
    titles = iter(spans)
    span = next(titles, None)
    position = 0
    for start, piece in kept:
        stop = start + len(piece)
        while span and span[0] < stop:
            left, right, whole = span
            if right > start:
                yield (
                    position + max(left, start) - start,
                    position + min(right, stop) - start,
                    whole and start <= left and right <= stop,
                )
            if right > stop:
                break
            span = next(titles, None)
        position += len(piece) + 1


def title_contexts(text, pattern, spans):
    titles = iter(spans)
    title = next(titles, None)
    for match in pattern.finditer(text):
        while title and title[1] <= match.start():
            title = next(titles, None)
        yield match, title if title and title[0] <= match.start() else None


def work_mentions(text, spans):
    for match, title in title_contexts(text, WORK, spans):
        kind = match[0]
        left = text[max(0, match.start() - MAX_SYLLABLES) : match.start()]
        stem = NON_CJK.split(left)[-1]
        if len(stem) < 2:
            continue
        # A marked title must match in full, even across punctuation. Keep
        # its left boundary until the independently attested name is known.
        if title:
            start, stop, whole = title
            complete = whole and match.end() + 1 == stop
            title_prefix = match.start() - start - 1
        else:
            complete = bool(WORK_END.match(text, match.end()))
            title_prefix = None
        yield stem, kind, complete, title_prefix


def wiki_counts(documents, titles):
    names = defaultdict(Mentions)
    works = defaultdict(Mentions)
    contexts = []
    for doc, text in documents:
        spans = title_spans(text) if titles is None else titles.get(doc, ())
        for match, title in title_contexts(text, NAME, spans):
            name = match[1]
            if not WORK.search(name) and not TRAILING.search(name):
                names[name].record(doc, nested=title is not None)
        mentions = Counter(work_mentions(text, spans))
        contexts.extend((doc, mention, count) for mention, count in mentions.items())
    # Resolve the longest independently attested surname immediately before a
    # work type. With no name evidence, only retain a bounded fragment for review.
    for doc, (stem, kind, complete, title_prefix), count in contexts:
        start = max(0, len(stem) + len(kind) - MAX_SYLLABLES)
        name = next(
            (
                stem[i:]
                for i in range(start, len(stem) - 1)
                if stem[i:] in names and names[stem[i:]].standalone
            ),
            None,
        )
        if name is None:
            if start:
                continue
            name = stem
        full = name + kind
        names[name].record(doc, nested=True, count=count)
        names[name].related.add(full)
        nested = not complete or (title_prefix is not None and title_prefix != len(name))
        works[full].record(doc, nested=nested, count=count)
        works[full].related.add(name)
    for name, hits in names.items():
        if hits.related:
            yield name, "name", hits, len(hits.standalone)
    for full, hits in works.items():
        yield full, "work", hits, len(names[next(iter(hits.related))].standalone)


@dataclass
class Vocabulary:
    basic: dict[str, set[str]]
    characters: dict[str, set[str]]
    existing: set[str]

    @classmethod
    def load(cls, data):
        basic, characters, existing = defaultdict(set), defaultdict(set), set()
        for kind in ("basic", "base"):
            with (data / f"generated/vocab-{kind}.tsv").open(encoding="utf-8") as stream:
                for line in stream:
                    if line.startswith("#"):
                        continue
                    text, reading, *_ = line.rstrip().split("\t")
                    if kind == "basic":
                        basic[text].add(reading)
                    else:
                        existing.add(text)
                        if len(text) == 1:
                            characters[text].add(reading)
        return cls(basic, characters, existing)

    def verify(self, text):
        # Require an unambiguous standard reading and proof for each character
        # in the actual base. A weight or highest-prior path proves neither.
        result = []
        for ch in text:
            options = self.basic.get(ch, set())
            if not options:
                return None, "unknown"
            if len(options) != 1:
                return None, "ambiguous"
            syllable = next(iter(options))
            if syllable not in self.characters.get(ch, set()) or not re.fullmatch("[a-z]+", syllable):
                return None, "unverified"
            result.append(syllable)
        return " ".join(result), None


def discover(
    documents: Iterable[tuple[str, str]],
    *,
    source: str,
    purpose: str,
    vocabulary: Vocabulary | None = None,
    min_documents: int = 2,
    titles: dict[str, list[tuple[int, int, bool]]] | None = None,
) -> Iterator[dict]:
    if purpose != "discovery" or source != "wikipedia" or not approved(source, purpose):
        return
    if min_documents < 2:
        raise ValueError("at least two documents required")
    entry = SOURCES[source]
    docs = unique_documents(documents)
    info = dict(
        source=source,
        source_count=1,
        version=entry["revision"],
        license=entry["accuracy"]["license"],
        attribution=entry["accuracy"]["attribution"],
        purpose=purpose,
    )
    for text, layer, hits, names in wiki_counts(docs, titles):
        row = dict(
            **info,
            text=text,
            layer=layer,
            documents=len(hits.documents),
            raw_count=hits.raw,
            nested_count=hits.nested,
            standalone_count=hits.raw - hits.nested,
            standalone_documents=len(hits.standalone),
            related=sorted(hits.related),
            name_documents=names,
            evidence_ids=sorted(hits.standalone)[:min_documents],
        )
        yield adjudicate(row, vocabulary, min(names, len(hits.standalone)) >= min_documents)


def adjudicate(row, vocabulary, supported):
    text = row["text"]
    reading, reason = vocabulary.verify(text) if vocabulary else (None, "unverified")
    if vocabulary and text in vocabulary.existing:
        reason = "existing"
    if not supported:
        reason = reason or "insufficient_documents"
    return {
        **row,
        "reading": reading,
        "approved": reason is None,
        "reason": reason or "independent_and_verified",
    }


def read_documents(path):
    with path.open(encoding="utf-8") as stream:
        pairs = (line.rstrip("\n").split("\t", 1) for line in stream)
        for doc, group in groupby(pairs, key=lambda pair: pair[0]):
            yield doc, "\n".join(text for _, text in group)


def export(data, audit, directory, min_documents, titles):
    vocab = Vocabulary.load(data)
    layers = {"name": [], "work": [], "phrase": []}
    for source, record in audit["sources"].items():
        if not record["discovery"]:
            continue
        path = directory / (record["training_file"] or f"{source}.tmp")
        rows = discover(
            read_documents(path),
            source=source,
            purpose="discovery",
            vocabulary=vocab,
            titles=titles,
            min_documents=min_documents,
        )
        reasons = Counter()
        with (directory / f"{source}.jsonl").open("w", encoding="utf-8") as out:
            for row in rows:
                reasons[row["reason"]] += 1
                out.write(json.dumps(row, ensure_ascii=False, sort_keys=True) + "\n")
                if row["approved"]:
                    layers[row["layer"]].append((row["text"], row["reading"]))
        record["reasons"] = reasons
        if not record["training_file"]:
            path.unlink()
    for layer, rows in layers.items():
        write_rows(sorted(rows), directory / f"{layer}.tsv")
    audit["limits"] = dict(min_documents=min_documents)
    audit["layers"] = {layer: len(rows) for layer, rows in layers.items()}
    audit["outputs"] = {p.name: digest(p) for p in sorted(directory.iterdir())}
    (directory / "manifest.json").write_text(
        json.dumps(audit, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )


def run(data: Path, samples: Path, manifest: Path, out: Path, min_documents: int):
    if min_documents < 2:
        raise ValueError("at least two documents required")
    if out.exists():
        raise FileExistsError(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=out.parent) as tmp:
        directory = Path(tmp)
        audit, titles = prepare(data, samples, manifest, directory)
        export(data, audit, directory, min_documents, titles)
        directory.rename(out)
