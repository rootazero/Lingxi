from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from lingxi_experiments.grid import GRIDS, extensions, choose_candidate, expand_grid, ScanConfig, ScanResult


class GridTests(unittest.TestCase):
    def test_grid_preserves_all_historical_points_and_stops_after_two_extensions(self):
        self.assertEqual(GRIDS["abbrev_penalty"], [-.69,-1.4,-2.5,-3.5,-4.6,-6.9])
        self.assertEqual(GRIDS["partial_penalty"], [-.69,-1.5,-3,-4.6,-6.9])
        self.assertEqual(GRIDS["fuzzy_penalty"], [-.35,-.69,-1,-1.4,-2,-3,-4.6])
        self.assertEqual(GRIDS["correction_penalty"], [-1.4,-2.3,-3,-4.6,-6.9])
        self.assertEqual(GRIDS["personal_k"], [8,32,64,200,512])
        self.assertEqual(GRIDS["personal_mu_cap"], [.1,.2,.3,.4,.5])
        values = GRIDS["abbrev_penalty"][:]
        scores = {v:i for i,v in enumerate(values)}
        self.assertEqual(extensions("abbrev_penalty", scores), [-9.2])
        scores[-9.2] = 6
        self.assertEqual(extensions("abbrev_penalty", scores), [-11.5])
        scores[-11.5] = 7
        self.assertEqual(extensions("abbrev_penalty", scores), [])
        self.assertEqual(extensions("fuzzy_penalty", {v:-i for i,v in enumerate(GRIDS["fuzzy_penalty"])}), [0])
        self.assertEqual(extensions("personal_k", {8:0,32:1,64:2,200:3,512:4}), [1024])
        self.assertEqual(extensions("personal_mu_cap", {.1:1,.5:2}), [])
        runs = expand_grid(ScanConfig("learning", ("tiny",), ("quanpin", "xiaohe"), learning_mode="learn"))
        self.assertEqual(len(runs), 50)
        self.assertEqual(len({(r.learner_config["personal_k"],r.learner_config["personal_mu_cap"]) for r in runs}), 25)

    def test_selection_requires_clean_input_and_cross_domain_constraints(self):
        default = {"abbrev_penalty":-3.5}
        baseline = ScanResult(default,100,100,10,0)
        worse_clean = ScanResult({"abbrev_penalty":-6.9},99,100,100,10)
        better = ScanResult({"abbrev_penalty":-4.6},100,100,11,1)
        selected = choose_candidate([baseline,worse_clean,better], default)
        self.assertEqual(selected.values, better.values)
        self.assertEqual(choose_candidate([baseline], default).reason, "no_difference")
        self.assertEqual(choose_candidate([worse_clean],default,baseline=baseline).reason, "no_eligible_configuration")
        kdefault = {"personal_k":8,"personal_mu_cap":.5}
        kb = ScanResult(kdefault,100,100,10,0,cross_matched=1000,cross_ref_chars=1000)
        edge = ScanResult({"personal_k":32,"personal_mu_cap":.5},100,100,11,1,cross_matched=996,cross_ref_chars=1000)
        bad = ScanResult({"personal_k":64,"personal_mu_cap":.4},100,100,12,1,cross_matched=995,cross_ref_chars=1000)
        self.assertEqual(choose_candidate([kb,edge,bad], kdefault).values, edge.values)
        tie = ScanResult({"personal_k":8,"personal_mu_cap":.4},100,100,11,1,cross_matched=1000,cross_ref_chars=1000)
        self.assertEqual(choose_candidate([kb,tie,edge], kdefault).values, edge.values)
        self.assertEqual(choose_candidate([kb,edge],kdefault,combination_valid=False).reason,"combination_failed")


if __name__ == "__main__":
    unittest.main()
