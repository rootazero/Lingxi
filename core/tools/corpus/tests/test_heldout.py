from lingxi_corpus.heldout import clauses, is_heldout, split


def test_is_heldout_is_deterministic_and_roughly_one_percent():
    assert is_heldout("固定句子") == is_heldout("固定句子")
    hits = sum(is_heldout(f"第{i}句测试") for i in range(20000))
    assert 100 <= hits <= 300


def test_clauses_split_on_non_cjk_and_keep_4_to_40_chars():
    assert clauses("今天天气，真不错啊abc我们去公园") == ["今天天气", "真不错啊", "我们去公园"]
    assert clauses("短，句") == []
    assert clauses("长" * 41) == []
    assert clauses("正好四字") == ["正好四字"]


def test_split_writes_train_and_capped_heldout(tmp_path):
    src = tmp_path / "all.txt"
    lines = [f"第{i}句测试句子" for i in range(3000)]
    src.write_text("\n".join(lines) + "\n", encoding="utf-8")
    train = tmp_path / "train.txt"
    held = tmp_path / "heldout.txt"
    stats = split(src, train, held, cap=5)
    train_lines = train.read_text(encoding="utf-8").splitlines()
    held_lines = held.read_text(encoding="utf-8").splitlines()
    assert len(train_lines) + stats.heldout_sentences == 3000
    assert stats.heldout_sentences >= 5
    assert len(held_lines) == 5
    assert stats.heldout_clauses == 5
    assert not set(held_lines) & set(train_lines)
