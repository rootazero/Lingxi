"""Train on the approved split, with exact-length batches for the backward GRU."""

import argparse
import json
import random
import time
from collections import Counter, defaultdict

import torch
from torch import nn

from prepare import DATA, OUT, SEED, pairs, rust_syllables, sha256

CAP = 4096


class Model(nn.Module):
    def __init__(self, size):
        super().__init__()
        self.embedding = nn.Embedding(len(rust_syllables()), 64)
        self.gru = nn.GRU(64, 96, batch_first=True, bidirectional=True)
        self.head = nn.Linear(192, size)

    def forward(self, syllables):
        state, _ = self.gru(self.embedding(syllables))
        return self.head(state)


def fit(rows, *, epochs, batch_size, seed):
    rng = random.Random(seed)
    torch.manual_seed(seed)
    ids = {s: i for i, s in enumerate(rust_syllables())}
    frequency = Counter(ch for text, _ in rows for ch in text)
    vocabulary = {ch for ch, _ in frequency.most_common(CAP)}
    groups = defaultdict(list)
    readings = {}
    for index, (text, reading) in enumerate(rows):
        if vocabulary.issuperset(text):
            groups[len(text)].append(index)
            for ch, key in zip(text, reading.split(), strict=True):
                if readings.setdefault(ch, ids[key]) != ids[key]:
                    raise ValueError("ambiguous training character")
    chars = sorted(readings.items())
    if not chars:
        raise ValueError("empty training set")
    indices = {ch: i for i, (ch, _) in enumerate(chars)}
    model = Model(len(chars))
    optimizer = torch.optim.AdamW(model.parameters(), lr=0.003)
    sid = torch.tensor([i for _, i in chars])
    # A position competes only against characters with the same verified reading.
    allowed = sid[None, :] == torch.arange(len(ids))[:, None]
    examples = sum(map(len, groups.values()))
    tokens = sum(n * len(group) for n, group in groups.items())
    print(
        f"vocabulary={len(chars)} sampled={len(rows)} retained={examples} tokens={tokens} parameters={sum(p.numel() for p in model.parameters())}"
    )
    targets = [
        torch.tensor([[indices[ch] for ch in rows[i][0]] for i in group])
        for group in groups.values()
    ]
    for epoch in range(epochs):
        started = time.perf_counter()
        batches = [
            chunk
            for group in targets
            for chunk in group[torch.randperm(len(group))].split(batch_size)
        ]
        rng.shuffle(batches)
        loss_sum = 0.0
        for y in batches:
            x = sid[y]
            logits = model(x).masked_fill(~allowed[x], -torch.inf)
            loss = nn.functional.cross_entropy(logits.flatten(0, 1), y.flatten())
            if not torch.isfinite(loss):
                raise ValueError("nonfinite loss")
            optimizer.zero_grad(set_to_none=True)
            loss.backward()
            optimizer.step()
            loss_sum += loss.item() * y.numel()
        elapsed = time.perf_counter() - started
        print(
            f"epoch={epoch + 1} seconds={elapsed:.3f} pairs/s={examples / elapsed:.1f} loss={loss_sum / tokens:.6f}",
            flush=True,
        )
    return model.eval(), chars


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--sample", type=int, required=True)
    parser.add_argument("--epochs", type=int, required=True)
    parser.add_argument("--batch-size", type=int, default=128)
    parser.add_argument("--threads", type=int, default=4)
    parser.add_argument("--pilot", action="store_true")
    args = parser.parse_args()
    if min(args.sample, args.epochs, args.batch_size, args.threads) < 1:
        parser.error("positive counts required")
    torch.set_num_threads(args.threads)
    meta = json.loads((DATA / "metadata.json").read_text())
    size = meta["splits"]["train"]["pairs"]
    chosen = set(random.Random(SEED).sample(range(size), args.sample))
    rows, docs = [], []
    for i, (doc, text, reading) in enumerate(pairs("train")):
        if i in chosen:
            rows.append((text, reading))
            docs.append(doc)
    print(vars(args), f"seed={SEED} documents={len(set(docs))}")
    model, chars = fit(rows, epochs=args.epochs, batch_size=args.batch_size, seed=SEED)
    if not args.pilot:
        vocabulary = {ch for ch, _ in chars}
        used = {
            doc
            for doc, (text, _) in zip(docs, rows, strict=True)
            if vocabulary.issuperset(text)
        }
        pages = OUT / "pages.txt"
        pages.write_text("".join(f"{doc}\n" for doc in sorted(used)))
        print(f"training_documents={len(used)}")
        state = dict(
            pages_sha256=sha256(pages),
            params=model.state_dict(),
            characters=chars,
            config=vars(args),
            seed=SEED,
            metadata_sha256=sha256(DATA / "metadata.json"),
        )
        torch.save(state, OUT / "train.pt")


if __name__ == "__main__":
    main()
