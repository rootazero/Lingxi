import unittest
from lingxi_experiments.grid import ScanResult, choose_candidate
from lingxi_experiments.scan_config import validate_grid


class RealScanConstraintsTests(unittest.TestCase):
    def test_one_scheme_regression_is_not_hidden_by_other_scheme_improvement(self):
        defaults={'fuzzy_penalty':-1.4}
        try:
            baseline=ScanResult(defaults,24,30,18,2,
                 clean_by_scheme={'quanpin':{'matched':12,'ref_chars':15},'xiaohe':{'matched':12,'ref_chars':15}})
            candidate=ScanResult({'fuzzy_penalty':-3},24,30,20,3,
                 clean_by_scheme={'quanpin':{'matched':11,'ref_chars':15},'xiaohe':{'matched':13,'ref_chars':15}})
        except TypeError:
            self.fail('per-scheme clean constraints are missing')
        self.assertEqual(choose_candidate([baseline,candidate],defaults).values,defaults)

    def test_cross_domain_drop_is_compared_with_cold_not_default_trained(self):
        defaults={'personal_k':8,'personal_mu_cap':.5}
        baseline=ScanResult(defaults,100,100,100,10,998,1000)
        candidate=ScanResult({'personal_k':32,'personal_mu_cap':.2},100,100,101,11,994,1000)
        cold=ScanResult({},100,100,0,0,1000,1000)
        try:
            chosen=choose_candidate([baseline,candidate],defaults,cross_baseline=cold)
        except TypeError:
            self.fail('independent cold cross-domain baseline is missing')
        self.assertEqual(chosen.values,defaults)

    def test_grid_declares_every_clean_and_target_dataset_once(self):
        config={'purpose':'scan','learning_mode':'cold','datasets':['clean','typed']}
        grid={'kind':'spelling','axis':'abbrev_penalty','clean_datasets':['clean'],
              'target_datasets':{'abbrev_penalty':['typed']}}
        try:
            self.assertEqual(validate_grid(grid,config),grid)
        except ValueError as error:
            self.fail('independent clean and target declarations missing: '+str(error))
        with self.assertRaises(ValueError):
            validate_grid(dict(grid,target_datasets={'abbrev_penalty':['clean']}),config)

    def test_flat_learning_target_keeps_only_defaults_that_meet_cross_constraint(self):
        defaults={'personal_k':8,'personal_mu_cap':.5}
        baseline=ScanResult(defaults,100,100,100,10,990,1000)
        candidate=ScanResult({'personal_k':8,'personal_mu_cap':.2},100,100,100,10,998,1000)
        cold=ScanResult({},0,0,0,0,1000,1000)
        self.assertEqual(choose_candidate([baseline,candidate],defaults,cross_baseline=cold).values,
                         candidate.values)
