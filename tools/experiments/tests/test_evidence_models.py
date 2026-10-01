"""索引边界不能接受缺失身份、重复运行和无理由空值。"""
import importlib
import importlib.util
import unittest


def group():
    return {"group_id": "hand-q", "kind": "measurement", "status": "success",
            "scheme": "quanpin", "parent_group_id": None, "config": {},
            "commands": [], "build": {}, "inputs": [], "outputs": [],
            "report_refs": [], "reproduction": {},
            "not_applicable": {"parent_group_id": "top-level"}}


def index():
    return {"schema_version": 1, "batch": "d", "generated_from": {},
            "roots": {}, "groups": [group()], "coverage": {}}


class EvidenceModelsTest(unittest.TestCase):
    def validate(self, value):
        name = "lingxi_experiments.evidence_models"
        self.assertIsNotNone(importlib.util.find_spec(name), "index contract missing")
        importlib.import_module(name).validate_index(value)

    def test_missing_fields_and_duplicate_id(self):
        value = index()
        self.validate(value)
        value["groups"].append(group())
        with self.assertRaises(ValueError):
            self.validate(value)
        value = index()
        del value["groups"][0]["config"]
        with self.assertRaises(ValueError):
            self.validate(value)

    def test_null_requires_reason_and_invalid_sha_rejected(self):
        value = index()
        value["groups"][0]["config"] = None
        with self.assertRaises(ValueError):
            self.validate(value)
        value["groups"][0]["not_applicable"]["config"] = "script-defined"
        self.validate(value)
        value["groups"][0]["outputs"] = [{"sha256": "wrong"}]
        with self.assertRaises(ValueError):
            self.validate(value)
