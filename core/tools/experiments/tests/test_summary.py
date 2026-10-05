from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from lingxi_experiments.summary import summarize


def report(lengths):
    cases = [dict(data_row=i+1,physical_line=i+3,status="evaluated",reason=None,reference="好"*n,
                  hypothesis="好"*n,typed_keys="ha"*n,canonical_keys=None,matched=n,ref_chars=n,exact=True,teaching=None)
             for i,n in enumerate(lengths)]
    totals = dict(evaluated=len(cases),skipped=0,exact=len(cases),matched=sum(lengths),ref_chars=sum(lengths),
                  keys=sum(len(c["typed_keys"]) for c in cases),char_accuracy=1,sentence_accuracy=1)
    return dict(schema_version=1,scheme="quanpin",passes=[dict(kind="eval",totals=totals,cases=cases)])


class SummaryTests(unittest.TestCase):
    def test_summary_uses_integer_totals_and_changed_subset(self):
        source = report([4]*200)
        summary = summarize(source, [{"id":"polyphone-20","data_rows":list(range(181,201))}], changed_rows=[181,190])
        self.assertEqual(summary[0]["subsets"]["polyphone-20"]["evaluated"],20)
        self.assertEqual(summary[0]["subsets"]["changed"]["evaluated"],2)
        longs = summarize(report([12]*30+[18]*30), [])
        self.assertEqual(longs[0]["subsets"]["long-11-15"]["evaluated"],30)
        self.assertEqual(longs[0]["subsets"]["long-16-20"]["evaluated"],30)
        self.assertIsNone(summary[0]["subsets"]["long-16-20"]["char_accuracy"])
        source["passes"][0]["totals"]["matched"] -= 1
        with self.assertRaisesRegex(ValueError,"totals"):
            summarize(source, [])

    def test_skipped_zero_and_duplicate_rows_cannot_inflate_metrics(self):
        source = report([12])
        case = source["passes"][0]["cases"][0]
        case.update(status="skipped",reason="max_keys",hypothesis=None,matched=None,exact=None)
        source["passes"][0]["totals"].update(evaluated=0,skipped=1,exact=0,matched=0,ref_chars=0,keys=0,
                                                  char_accuracy=None,sentence_accuracy=None)
        summary = summarize(source,[],changed_rows=[])
        self.assertIsNone(summary[0]["totals"]["char_accuracy"])
        self.assertEqual(summary[0]["totals"]["skipped_ref_chars"],12)
        source["passes"][0]["cases"].append(case)
        with self.assertRaisesRegex(ValueError,"duplicate"):
            summarize(source,[])


if __name__ == "__main__":
    unittest.main()
