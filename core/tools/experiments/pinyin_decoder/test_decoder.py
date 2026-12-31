import json
import shutil

import numpy as np
import pytest
import torch

from prepare import rust_syllables, split_document, verified_pairs
from train import fit
from export import Decoder, export_package, rank, sha256
from evaluate import Metrics, read_replay


@pytest.fixture(scope="module")
def trained(tmp_path_factory):
    # 同音的星和猩必须由前后音节区分。
    rows = [("星灯", "xing deng"), ("猩球", "xing qiu"), ("灯星灯", "deng xing deng")]
    torch.set_num_threads(1)
    model, chars = fit(rows * 8, epochs=15, batch_size=8, seed=41)
    root = tmp_path_factory.mktemp("package")
    digest = export_package(model, chars, root)
    return model, chars, root, digest


def test_decode_without_preview(trained):
    _, _, root, digest = trained
    decode = Decoder(root, digest).decode
    for target, keys in [("星灯", ["xing", "deng"]), ("猩球", ["xing", "qiu"])]:
        assert target in dict(decode(keys, 2))
        assert decode(keys, 1)[0][0] == target
    assert len(decode(["xing"] * 32, 2)) == 2


def test_export_roundtrip(trained):
    model, chars, root, digest = trained
    decoder = Decoder(root, digest)
    for keys in [["xing"], ["xing", "qiu"], ["deng", "xing", "deng"], ["xing"] * 32]:
        ids = [rust_syllables().index(s) for s in keys]
        with torch.no_grad():
            scores = model(torch.tensor([ids]))[0].numpy()
        exported_top = decoder.decode(keys, 2)[0][0]
        training_top = rank(scores, ids, chars, 2)[0][0]
        assert exported_top == training_top
        np.testing.assert_allclose(decoder.scores(ids), scores, atol=1e-5, rtol=1e-5)


def test_rust_ids_and_reading_filter():
    keys = rust_syllables()
    assert len(keys) == 414 and keys[192] == "lve"
    assert {"lv", "nv", "lve", "nve"} <= set(keys)
    assert not {"lü", "nüe", "nue", "lue"}.intersection(keys)
    assert len({split_document(str(i)) for i in range(1000)}) == 3
    from collections import Counter

    counts = Counter()
    proof = {"女": ("nv", None), "略": ("lve", None), "行": (None, "ambiguous")}
    docs = [("1", "女略，行略。"), ("2", "女略，女甲。"), ("3", "略女")]
    assert list(verified_pairs(docs, proof, {"略女"}, counts)) == [
        ("1", "女略", "nv lve")
    ]
    assert (
        counts["duplicate"]
        == counts["ambiguous"]
        == counts["development"]
        == counts["unknown"]
        == 1
    )


@pytest.mark.parametrize(
    "keys,limit",
    [
        ([], 1),
        (["xing"] * 33, 2),
        (["xxx"], 2),
        (["lü"], 2),
        (["ni"], 2),
        (["xing"], 0),
        (["xing"], 3),
        ([None], 2),
    ],
)
def test_reject_input(trained, keys, limit):
    assert Decoder(*trained[2:]).decode(keys, limit) == []


@pytest.mark.parametrize("bad", [np.nan, np.inf, -np.inf])
def test_nonfinite(trained, bad, monkeypatch):
    decoder = Decoder(*trained[2:])
    monkeypatch.setattr(
        decoder, "scores", lambda ids: np.full((1, len(trained[1])), bad)
    )
    assert decoder.decode(["xing"], 2) == []


@pytest.mark.parametrize(
    "fault",
    ["manifest", "missing", "corrupt", "model", "mapping", "version", "weights"],
)
def test_reject_package(trained, fault, tmp_path):
    _, _, source, digest = trained
    root = shutil.copytree(source, tmp_path / "package")
    path = root / "manifest.json"
    manifest = json.loads(path.read_text())
    if fault == "manifest":
        digest = "0" * 64
    elif fault == "missing":
        (root / "syllables.json").unlink()
    elif fault == "corrupt":
        (root / "characters.json").write_text("[]")
    else:
        if fault in ("model", "mapping"):
            name = "decoder.onnx" if fault == "model" else "characters.json"
            (root / name).write_text("[]")
            manifest["sha256"][name] = sha256(root / name)
        else:
            manifest[fault] = True if fault == "weights" else 999
        path.write_text(json.dumps(manifest))
        digest = sha256(path)
    with pytest.raises(ValueError):
        Decoder(root, digest)


def test_metrics_include_unsupported_and_runner_up():
    m = Metrics()
    m.add("星灯", [("猩灯", -0.2), ("星灯", -1.7)])
    m.add("星球", [])
    assert (m.characters, m.correct, m.sentences, m.top1, m.top2) == (4, 1, 2, 0, 1)


def test_replay_requires_all_rows_and_complete_walk():
    record = dict(
        case="row-1",
        scheme="quanpin",
        dictionary="base+domain",
        mode="cold",
        initial_rank=None,
        retyped_rank=None,
        retype_matches=True,
        visited=4,
        page_starts=[0, 3],
    )
    assert read_replay(["ACCURACY " + json.dumps(record)], 1) == {1: None}
    for bad in [[], ["ACCURACY " + json.dumps(record | {"page_starts": [0]})]]:
        with pytest.raises(ValueError):
            read_replay(bad, 1)


def test_runner_up_changes_only_the_smallest_margin():
    # The second position has the smaller margin, despite its higher raw logits.
    scores = np.array([[2.0, 0.0, 42.0, 41.0], [50.0, 51.0, 12.0, 13.0]])
    chars = [("星", 1), ("猩", 1), ("灯", 2), ("登", 2)]
    best, second = rank(scores, [1, 2], chars, 2)
    assert (best[0], second[0]) == ("星登", "星灯")
    assert second[1] == pytest.approx(best[1] - 1.0)


def test_replay_excludes_truncated_keys_before_sampling():
    from evaluate import select_replay

    rows = [
        ("1", "灯" * 12, " ".join(["deng"] * 12)),
        ("2", "灯" * 13, " ".join(["deng"] * 13)),
        ("3", "啊" * 25, " ".join(["a"] * 25)),
    ]
    assert select_replay(rows) == [(rows[0][1], rows[0][2])]


def test_refuse_unapproved_source(tmp_path, monkeypatch):
    import prepare

    monkeypatch.setattr(prepare, "DATA", tmp_path)
    path = tmp_path / "train.tsv"
    path.write_text("1\t星灯\txing deng\n")
    metadata = dict(
        input_sha256=prepare.SOURCE_SHA,
        preprocessing=prepare.PREPROCESS,
        source=dict(
            training=False, weights=False, training_file=None, repo="silver/lccc"
        ),
        seed=prepare.SEED,
        splits={"train": {"sha256": sha256(path)}},
    )
    (tmp_path / "metadata.json").write_text(json.dumps(metadata))
    with pytest.raises(ValueError):
        list(prepare.pairs("train"))
