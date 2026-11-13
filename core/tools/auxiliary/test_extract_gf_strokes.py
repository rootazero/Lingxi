"""Original geometry fixtures for the official PDF's reordered, two-column text layer."""
import unittest
from xml.etree.ElementTree import Element, SubElement

from extract_gf_strokes import page_rows


def page_fixture():
    page = Element("page")
    # Deliberately reverse the content stream: page_rows must follow geometry.
    rows = [
        (450, 150, "0003", "04E09", [(350, "1"), (360, "1"), (370, "1")], [(310, "3画")]),
        (200, 200, "0002", "04E8C", [(100, "1"), (110, "1")], [(60, "2"), (68, "画")]),
        (200, 150, "0001", "04E00", [(100, "1")], [(60, "1画")]),
    ]
    for x, y, index, ucs, digits, counts in rows:
        for position, text in [(x + 30, ucs), (x, index), *reversed(digits), *counts]:
            word = SubElement(page, "word", xMin=str(position), yMin=str(y), xMax=str(position + 8), yMax=str(y + 10))
            word.text = text
    return page


class ExtractGFTests(unittest.TestCase):
    def test_reordered_columns_and_split_count_labels_have_independent_stroke_sequences(self):
        actual = dict((index, (char, code)) for index, char, code in page_rows(page_fixture()))
        self.assertEqual(actual, {1: ("一", "1"), 2: ("二", "11"), 3: ("三", "111")})

    def test_missing_stroke_is_rejected_against_the_printed_count(self):
        page = page_fixture()
        word = next(word for word in page if word.attrib["xMin"] == "110" and word.attrib["yMin"] == "200")
        page.remove(word)
        with self.assertRaisesRegex(ValueError, "record 0002.*extracted 1 strokes; printed counts \\[2\\]"):
            list(page_rows(page))

    def test_ambiguous_printed_count_is_rejected(self):
        page = page_fixture()
        word = SubElement(page, "word", xMin="61", yMin="150", xMax="69", yMax="160")
        word.text = "1画"
        with self.assertRaisesRegex(ValueError, "record 0001.*printed counts \\[1, 1\\]"):
            list(page_rows(page))


if __name__ == "__main__":
    unittest.main()
