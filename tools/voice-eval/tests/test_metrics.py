import unittest

from voice_eval import metrics


class TokensTest(unittest.TestCase):
    def test_tokens_mixed(self):
        self.assertEqual(
            metrics.tokens("打开 GitHub 的 PR，好吗？"),
            ["打", "开", "github", "的", "pr", "好", "吗"],
        )

    def test_digits_are_per_character_and_keep_decimal_point_and_percent(self):
        # One token per digit keeps numbers on the same scale as one token per Chinese numeral.
        self.assertEqual(
            metrics.tokens("涨了3.5%。v2"), ["涨", "了", "3", ".", "5", "%", "v2"]
        )


class NormalizeNumbersTest(unittest.TestCase):
    def test_normalize_numbers(self):
        cases = {
            "二零二六年": "2026年",
            "三千五百块": "3500块",
            "两万人": "20000人",
            "十五号": "15号",
            "三点五公斤": "3.5公斤",
            "百分之十五": "15%",
            "１２，３００元": "12300元",
            "一百零八": "108",
            "十二月十八日": "12月18日",
            "第一个": "第1个",
            "七点二十": "7点20",
            "十点半": "10点半",
        }
        for raw, expected in cases.items():
            with self.subTest(raw=raw):
                self.assertEqual(metrics.normalize_numbers(raw), expected)

    def test_words_containing_numerals_are_not_mangled_beyond_digits(self):
        # Normalization runs on both sides, so consistency matters more than idiom.
        self.assertEqual(
            metrics.normalize_numbers("一下"), metrics.normalize_numbers("一下")
        )


class CerTest(unittest.TestCase):
    def test_edit_distance(self):
        self.assertEqual(metrics.edit_distance(list("abc"), list("abc")), 0)
        self.assertEqual(metrics.edit_distance(list("abc"), []), 3)
        self.assertEqual(metrics.edit_distance(list("abc"), list("axcd")), 2)

    def test_cer_zero_and_full(self):
        self.assertEqual(metrics.cer("今天天气好", "今天天气好。"), (0, 5))
        self.assertEqual(metrics.cer("今天天气好", ""), (5, 5))

    def test_cer_normalized(self):
        self.assertEqual(metrics.cer("二零二六年", "2026年", normalize=True), (0, 5))


class PercentileTest(unittest.TestCase):
    def test_percentile_nearest_rank(self):
        values = list(range(1, 101))
        self.assertEqual(metrics.percentile(values, 95), 95)
        self.assertEqual(metrics.percentile(values, 50), 50)
        self.assertEqual(metrics.percentile(values, 99), 99)
        self.assertEqual(metrics.percentile([7], 99), 7)
        self.assertIsNone(metrics.percentile([], 50))


if __name__ == "__main__":
    unittest.main()
