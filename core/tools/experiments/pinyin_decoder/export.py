"""Offline export and bounded independent decoder. The trusted digest is external."""

import hashlib
import json
import shutil

import numpy as np
import onnxruntime as ort

from prepare import (
    CORE,
    DATA,
    HAN,
    MAX_LENGTH,
    OUT,
    PREPROCESS,
    SEED,
    SOURCE_SHA,
    rust_syllables,
    sha256,
)

PACKAGE = OUT / "package"
MODEL = "decoder.onnx"
LICENSE3 = "LICENSE-CC-BY-SA-3.0.txt"
LICENSE4 = "LICENSE-CC-BY-SA-4.0.txt"
LICENSE4_SHA = "28a9529c7d0bb4dc51f4bf5c116a3d16ef247a052f7591466768ddf563fd1cf5"
LIMITS = {
    MODEL: 8 << 20,
    "characters.json": 128 << 10,
    "syllables.json": 8192,
    "NOTICE": 8192,
}
ATTRIBUTION = {LICENSE3: 65536, LICENSE4: 65536, "pages.txt": 16 << 20}


def contract(size):
    return dict(
        version=1,
        preprocessing=PREPROCESS,
        max_syllables=MAX_LENGTH,
        max_results=2,
        weights=False,
        opset=17,
        runtime="onnxruntime-1.24.2-cpu",
        input=dict(name="syllables", type="tensor(int64)", shape=[1, "length"]),
        output=dict(name="scores", type="tensor(float)", shape=[1, "length", size]),
    )


def export_package(model, chars, root, *, provenance=None):
    import torch

    root.mkdir(exist_ok=True, parents=True)
    torch.onnx.export(
        model.eval(),
        (torch.zeros((1, 2), dtype=torch.long),),
        root / MODEL,
        input_names=["syllables"],
        output_names=["scores"],
        opset_version=17,
        dynamic_axes={"syllables": {1: "length"}, "scores": {1: "length"}},
        dynamo=False,
    )
    (root / "syllables.json").write_text(json.dumps(rust_syllables()))
    (root / "characters.json").write_text(json.dumps(chars, ensure_ascii=False))
    manifest = contract(len(chars))
    files = LIMITS.copy()
    if provenance is None:
        manifest["source"] = "synthetic-test"
        (root / "NOTICE").write_text(
            "Original synthetic test fixture only. No production weights.\n"
        )
    else:
        source = provenance["source"]
        if sha256(OUT / LICENSE4) != LICENSE4_SHA or source["weights"] is not False:
            raise ValueError("license audit failed")
        manifest["source"] = "20231101.zh"
        manifest["training"] = provenance
        files.update(ATTRIBUTION)
        shutil.copyfile(CORE / "assets/licenses/wikipedia" / LICENSE3, root / LICENSE3)
        for name in (LICENSE4, "pages.txt"):
            shutil.copyfile(OUT / name, root / name)
        (root / "NOTICE").write_text(f"""Wikipedia contributors (20231101.zh)
https://huggingface.co/datasets/wikimedia/wikipedia/tree/{source["revision"]}
Page IDs in pages.txt. Source and contributor history per ID:
https://zh.wikipedia.org/?curid=ID
https://zh.wikipedia.org/w/index.php?curid=ID&action=history
Source revisions are a per-page mixture of CC BY-SA 3.0 and CC BY-SA 4.0.
Simplified, normalized, filtered, deduplicated and converted to syllable pairs.
Locally trained GRU weights treated as an adaptation under CC BY-SA 4.0.
Both license texts are included. No additional restrictions.
External release has not been approved by the project.
""")
    manifest["sha256"] = {name: sha256(root / name) for name in files}
    path = root / "manifest.json"
    path.write_text(json.dumps(manifest, indent=2, sort_keys=True))
    return sha256(path)


def checked_file(root, name, limit, digest):
    path = root / name
    if path.is_symlink() or not path.is_file() or not 0 < path.stat().st_size <= limit:
        raise ValueError(f"invalid file: {name}")
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(f"bad digest: {name}")
    return data


def by_syllable(chars):
    groups = [[] for _ in rust_syllables()]
    for i, (_, sid) in enumerate(chars):
        groups[sid].append(i)
    return [np.asarray(g, dtype=np.int64) for g in groups]


def rank(scores, ids, chars, limit, groups=None):
    if scores.shape != (len(ids), len(chars)) or not np.isfinite(scores).all():
        return []
    if groups is None:
        groups = by_syllable(chars)
    best = []
    total = 0.0
    second = None
    # Independent positions: the runner-up differs at the cheapest single substitution.
    for position, sid in enumerate(ids):
        group = groups[sid]
        if not len(group):
            return []
        values = scores[position, group].astype(np.float64)
        order = np.argsort(-values, kind="stable")
        best.append(chars[group[order[0]]][0])
        values -= values[order[0]]
        total -= float(np.log(np.exp(values).sum()))
        if limit == 2 and len(group) > 1:
            gap = float(values[order[1]])
            if second is None or gap > second[0]:
                second = gap, position, chars[group[order[1]]][0]
    result = [("".join(best), total)]
    if second:
        gap, position, replacement = second
        best[position] = replacement
        result.append(("".join(best), total + gap))
    return result


class Decoder:
    def __init__(self, root, manifest_sha256):
        try:
            self._load(root, manifest_sha256)
        except Exception as exc:
            raise ValueError("invalid decoder package") from exc

    def _load(self, root, digest):
        manifest = json.loads(checked_file(root, "manifest.json", 32768, digest))
        files = LIMITS.copy()
        if manifest["source"] == "20231101.zh":
            files.update(ATTRIBUTION)
            training = manifest["training"]
            if (
                training["input_sha256"] != SOURCE_SHA
                or training["source"]["weights"] is not False
            ):
                raise ValueError("invalid provenance")
        elif manifest["source"] != "synthetic-test":
            raise ValueError("invalid source")
        if set(files) != set(manifest["sha256"]) or manifest["weights"] is not False:
            raise ValueError("invalid inventory")
        data = {
            name: checked_file(root, name, size, manifest["sha256"][name])
            for name, size in files.items()
        }
        syllables = json.loads(data["syllables.json"])
        chars = json.loads(data["characters.json"])
        if (
            syllables != rust_syllables()
            or not isinstance(chars, list)
            or not 1 <= len(chars) <= 4096
        ):
            raise ValueError("invalid vocabulary")
        if any(
            len(ch) != 1
            or not HAN.fullmatch(ch)
            or type(sid) is not int
            or not 0 <= sid < len(syllables)
            for ch, sid in chars
        ) or len({ch for ch, _ in chars}) != len(chars):
            raise ValueError("invalid reading table")
        if any(manifest[k] != v for k, v in contract(len(chars)).items()):
            raise ValueError("incompatible contract")
        options = ort.SessionOptions()
        options.intra_op_num_threads = options.inter_op_num_threads = 1
        self.session = ort.InferenceSession(
            data[MODEL], sess_options=options, providers=["CPUExecutionProvider"]
        )
        for kind, tensors in [
            ("input", self.session.get_inputs()),
            ("output", self.session.get_outputs()),
        ]:
            (tensor,) = tensors
            if (
                dict(name=tensor.name, type=tensor.type, shape=tensor.shape)
                != manifest[kind]
            ):
                raise ValueError("tensor mismatch")
        self.ids = {s: i for i, s in enumerate(syllables)}
        self.chars = chars
        self.groups = by_syllable(chars)

    def scores(self, ids):
        return self.session.run(
            ["scores"], {"syllables": np.asarray([ids], dtype=np.int64)}
        )[0][0]

    def decode(self, syllables: list[str], limit: int) -> list[tuple[str, float]]:
        if (
            type(limit) is not int
            or limit not in (1, 2)
            or not isinstance(syllables, list)
            or not 1 <= len(syllables) <= MAX_LENGTH
            or any(not isinstance(key, str) or key not in self.ids for key in syllables)
        ):
            return []
        ids = [self.ids[key] for key in syllables]
        try:
            return rank(self.scores(ids), ids, self.chars, limit, self.groups)
        except Exception:
            # A failed ORT call must leave the caller's original L1 result intact.
            return []


def main():
    import torch
    from train import Model

    state = torch.load(OUT / "train.pt", map_location="cpu", weights_only=True)
    meta = DATA / "metadata.json"
    if state["metadata_sha256"] != sha256(meta) or state["pages_sha256"] != sha256(
        OUT / "pages.txt"
    ):
        raise ValueError("mismatched training artifacts")
    provenance = json.loads(meta.read_text())
    if (
        provenance["input_sha256"] != SOURCE_SHA
        or state["seed"] != SEED
        or state["config"]["pilot"]
    ):
        raise ValueError("unexpected training input")
    provenance["config"] = state["config"]
    chars = state["characters"]
    model = Model(len(chars))
    model.load_state_dict(state["params"])
    digest = export_package(model, chars, PACKAGE, provenance=provenance)
    decoder = Decoder(PACKAGE, digest)
    with torch.no_grad():
        for length in (1, 2, 8, 17, 32):
            ids = [chars[i][1] for i in range(length)]
            expected = model(torch.tensor([ids]))[0].numpy()
            actual = decoder.scores(ids)
            np.testing.assert_allclose(actual, expected, atol=1e-4, rtol=1e-4)
            if rank(actual, ids, chars, 2)[0][0] != rank(expected, ids, chars, 2)[0][0]:
                raise ValueError("export changed top prediction")
            print(f"length={length} max_abs_error={np.abs(expected - actual).max()}")
    (OUT / "manifest.sha256").write_text(digest + "\n")
    print(f"manifest={digest} bytes={(PACKAGE / MODEL).stat().st_size}")


if __name__ == "__main__":
    main()
