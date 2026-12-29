"""Run only preparation in the corpus environment. Keep training free of PyArrow/OpenCC."""

import hashlib
import json
import re
import unicodedata
from collections import Counter
from contextlib import ExitStack
from functools import cache
from pathlib import Path

CORE = Path(__file__).resolve().parents[3]
TARGET = CORE.parent / "target"
OUT = TARGET / "accuracy/decoder"
DATA = OUT / "pairs"
SOURCE = "train-wikipedia.tsv"
SOURCE_SHA = "e6fb1be53abb84c71216342b48106cbba95f958977695e163e9ef29afcb0bddf"
DEV_SHA = "b36ef512a1ff3323e4138cc054325e57804c03b5cb6619e5e0504103fd2d5a25"
SEED = 20261229
PREPROCESS = "wiki-nfkc-han-mono-v1"
MAX_LENGTH = 32
SPLITS = ("train", "valid", "sealed")
HAN = re.compile(r"[㐀-䶿一-鿿]+")


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


@cache
def rust_syllables():
    source = (CORE / "crates/pinyin/src/syllable.rs").read_text()
    table = source.split("pub const SYLLABLES:")[1].split("= [")[1].split("];")[0]
    keys = re.findall(r'"([a-z]+)"', table)
    if len(keys) != 414 or keys != sorted(set(keys)):
        raise ValueError("unexpected Rust syllable table")
    return keys


def split_document(doc):
    key = hashlib.sha256(f"{SEED}:{doc}".encode()).digest()
    slot = int.from_bytes(key[:8], "big") % 100
    return "train" if slot < 98 else SPLITS[slot - 97]


def verified_pairs(rows, proof, blocked, counts):
    seen = set()
    for doc, sentence in rows:
        for text in HAN.findall(unicodedata.normalize("NFKC", sentence)):
            if not 2 <= len(text) <= MAX_LENGTH:
                counts["length"] += 1
                continue
            if any(word in text for word in blocked):
                counts["development"] += 1
                continue
            counts["checked"] += 1
            reading = []
            for ch in text:
                syllable, reason = proof.get(ch, (None, "unknown"))
                if reason:
                    counts[reason] += 1
                    break
                reading.append(syllable)
            else:
                if text in seen:
                    counts["duplicate"] += 1
                    continue
                seen.add(text)
                counts["retained"] += 1
                yield doc, text, " ".join(reading)


def prepare():
    from corpus.lexicon.discover import REGISTRY, Vocabulary, approved

    discovery = OUT.parent / "discovery"
    dev = OUT.parent / "baseline/dev.json"
    audit = json.loads((discovery / "manifest.json").read_text())
    source = audit["sources"]["wikipedia"]
    if not (
        approved("wikipedia", "training")
        and source["training"] is True
        and source["weights"] is False
        and source["training_file"] == SOURCE
        and sha256(REGISTRY) == audit["registry_sha256"]
        and sha256(dev) == DEV_SHA
        and audit["outputs"][SOURCE] == SOURCE_SHA == sha256(discovery / SOURCE)
    ):
        raise ValueError("unapproved training input")
    for kind in ("basic", "base"):
        name = f"generated/vocab-{kind}.tsv"
        if sha256(TARGET / "data" / name) != audit["input_sha256"][name]:
            raise ValueError("reading proof changed")
    blocked = {row["text"] for row in json.loads(dev.read_text())}
    vocabulary = Vocabulary.load(TARGET / "data")
    proof = {}
    for ch in vocabulary.basic:
        if len(ch) == 1:
            key, reason = vocabulary.verify(ch)
            proof[ch] = (
                (None, "unverified")
                if key and key not in rust_syllables()
                else (key, reason)
            )
    del vocabulary
    counts = Counter()
    docs = {s: set() for s in SPLITS}
    retained = {s: set() for s in SPLITS}
    pairs = Counter()
    DATA.mkdir(parents=True, exist_ok=True)
    with ExitStack() as stack:
        files = {s: stack.enter_context((DATA / f"{s}.tsv").open("w")) for s in SPLITS}
        stream = stack.enter_context((discovery / SOURCE).open())

        def documents():
            for line in stream:
                doc, sentence = line.rstrip("\n").split("\t", 1)
                docs[split_document(doc)].add(doc)
                yield doc, sentence

        for doc, text, reading in verified_pairs(documents(), proof, blocked, counts):
            split = split_document(doc)
            retained[split].add(doc)
            pairs[split] += 1
            files[split].write(f"{doc}\t{text}\t{reading}\n")
    if sum(map(len, docs.values())) != 885099:
        raise ValueError("unexpected document count")
    metadata = dict(
        seed=SEED,
        preprocessing=PREPROCESS,
        input_sha256=SOURCE_SHA,
        discovery_sha256=sha256(discovery / "manifest.json"),
        source=source,
        counts=counts,
        splits={
            s: dict(
                documents=len(docs[s]),
                used=len(retained[s]),
                pairs=pairs[s],
                sha256=sha256(DATA / f"{s}.tsv"),
            )
            for s in SPLITS
        },
    )
    (DATA / "metadata.json").write_text(json.dumps(metadata, indent=2))
    print(json.dumps(metadata["splits"]), counts)


def pairs(split):
    meta = json.loads((DATA / "metadata.json").read_text())
    path = DATA / f"{split}.tsv"
    if (
        meta["input_sha256"] != SOURCE_SHA
        or meta["preprocessing"] != PREPROCESS
        or meta["source"]["training"] is not True
        or meta["source"]["weights"] is not False
        or meta["source"]["training_file"] != SOURCE
        or meta["source"]["repo"] != "wikimedia/wikipedia"
        or meta["seed"] != SEED
        or split not in SPLITS
        or sha256(path) != meta["splits"][split]["sha256"]
    ):
        raise ValueError("invalid split")
    with path.open() as stream:
        for line in stream:
            yield line.rstrip("\n").split("\t")


if __name__ == "__main__":
    prepare()
