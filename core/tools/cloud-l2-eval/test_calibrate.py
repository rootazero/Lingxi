"""Task 10A 离线 Cloud L2 标定核心 - 失败测试。

约束（来自 task-10-brief.md 与 shared-contract.md §2.2）：
- z = 1.96，Wilson 下界 × 10000 取整；400/400 = 9904
- 抢首阈值 9900 bps
- 键长桶固定 4–7 / 8–15 / 16–4096
- 分桶键 6 元组：provider_revision / model_revision / prompt_revision / schema /
  edit_type / length_bucket
- 至少 200 dev，400 heldout 每桶
- 0 越界/自由生成接受
- Top1 不低于同例 L1 baseline
- 测试数据只作算法数值固定件，不作模型质量证据
- 缺响应输出"未标定，禁用抢首"，不填 mock 质量分
- 输出 review_required=true，不在运行时信任

失败测试先写：所有 RED，函数未实现；通过后实现；同一命令复跑 GREEN。
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest

# 把本目录加入 path 以便直接 import calibrate
HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import calibrate  # noqa: E402


# ----- 工具工厂 -----

def _identity(provider="prov-r1", model="mod-r1", prompt="prom-r1", schema="2"):
    return {
        "provider_revision": provider,
        "model_revision": model,
        "prompt_revision": prompt,
        "schema": schema,
    }


def _positive(case_id, expected_text="我们", keys="wmen", baseline="wmen",
              expected=None, allowed_edits=None, split="heldout",
              category="missing-key", identity=None, evidence_kind="recorded_engine",
              original_source="hand-200", scheme="quanpin",
              canonical_reading="wo men", own_context=None, corrected_keys=None):
    if allowed_edits is None:
        allowed_edits = [{"from": 2, "to": 2, "replace": "o"}]
    if corrected_keys is None:
        try:
            raw = keys.encode("ascii")
            for edit in reversed(allowed_edits):
                raw = raw[:edit["from"]] + edit["replace"].encode("ascii") + raw[edit["to"]:]
            corrected_keys = raw.decode("ascii")
        except UnicodeEncodeError:
            corrected_keys = ""
    if expected is None:
        expected = expected_text
    return {
        "case_id": case_id,
        "split": split,
        "original_source": original_source,
        "scheme": scheme,
        "keys": keys,
        "own_context": own_context,
        "baseline_top1": baseline,
        "expected_top1": expected,
        "allowed_edits": allowed_edits,
        "canonical_reading": canonical_reading,
        "corrected_keys": corrected_keys,
        "expected_text": expected_text,
        "expected_action": "correct",
        "category": category,
        "identity": identity if identity is not None else _identity(),
        "evidence_kind": evidence_kind,
    }


def _abstain(case_id, expected_text="我们", keys="a", baseline="",
             expected="", allowed_edits=None, split="heldout",
             category="boundary", identity=None, evidence_kind="synthetic_target",
             original_source="hand-200", scheme="quanpin"):
    if allowed_edits is None:
        allowed_edits = []
    return {
        "case_id": case_id,
        "split": split,
        "original_source": original_source,
        "scheme": scheme,
        "keys": keys,
        "own_context": None,
        "baseline_top1": baseline,
        "expected_top1": expected,
        "allowed_edits": allowed_edits,
        "canonical_reading": "",
        "corrected_keys": keys,
        "expected_text": expected_text,
        "expected_action": "abstain",
        "category": category,
        "identity": identity if identity is not None else _identity(),
        "evidence_kind": evidence_kind,
    }


def _success_response(case, top1=None, accepted=True, engine_validated=True,
                      identity=None, correction_text=None, correction_edits=None):
    if top1 is None:
        top1 = case["expected_top1"]
    src_identity = identity if identity is not None else case["identity"]
    return {
        "case_id": case["case_id"],
        "identity": dict(src_identity),
        "top1": top1,
        "correction_accepted": accepted,
        "correction_text": correction_text if correction_text is not None else (
            case["expected_text"] if accepted else None
        ),
        "correction_reading": case["canonical_reading"] if accepted else None,
        "correction_edits": correction_edits if correction_edits is not None else (
            case["allowed_edits"] if accepted else None
        ),
        "engine_validated": engine_validated,
    }


def _bucket_400_success():
    """构造单桶：400 全成功 heldout + 200 全成功 dev，期望 Wilson 9904 激活。

    每条 case 拥有独立 keys/expected（baseline 与 expected 不同），保证
    semantic fingerprint 互不相同，让 400 条 heldout 真正成为 400 条独立证据。

    dev 在前、heldout 在后，使 `cases[-1]` 落在最后一个 heldout case 上（被
    多个回归/阈值测试用来「最后一个 case top1 = baseline」之类的微调）。
    每条 case 持有独立的 identity 字典（不共享），避免外部 mutation 把所有
    case 一起改写。
    """
    cases, responses = [], []
    edit = [{"from": 2, "to": 2, "replace": "o"}]
    for i in range(200):
        keys = f"wm{i:04d}"
        expected = f"women{i:04d}"
        c = _positive(
            f"dev-{i:04d}",
            keys=keys,
            baseline=keys,
            expected=expected,
            expected_text=expected,
            split="dev",
            identity=_identity(),
            allowed_edits=edit,
            original_source=f"fixture-dev-{i:04d}",
        )
        cases.append(c)
        responses.append(_success_response(c))
    for i in range(400):
        keys = f"hm{i:04d}"
        expected = f"womenh{i:04d}"
        c = _positive(
            f"held-{i:04d}",
            keys=keys,
            baseline=keys,
            expected=expected,
            expected_text=expected,
            identity=_identity(),
            allowed_edits=edit,
            original_source=f"fixture-heldout-{i:04d}",
        )
        cases.append(c)
        responses.append(_success_response(c))
    return cases, responses


# ===== Wilson 数值固定件 =====

class WilsonNumericalTest(unittest.TestCase):
    def test_400_400_equals_9904(self):
        v = calibrate.wilson_lower(400, 400)
        self.assertEqual(int(v * 10000), 9904)

    def test_399_400_below_threshold(self):
        v = calibrate.wilson_lower(399, 400)
        self.assertLess(int(v * 10000), 9900)

    def test_400_400_above_threshold(self):
        v = calibrate.wilson_lower(400, 400)
        self.assertGreaterEqual(int(v * 10000), 9900)

    def test_zero_total_returns_zero(self):
        self.assertEqual(calibrate.wilson_lower(0, 0), 0.0)

    def test_0_100_below_threshold(self):
        v = calibrate.wilson_lower(0, 100)
        self.assertLess(int(v * 10000), 9900)

    def test_350_350_below_threshold(self):
        """350 全成功因样本量不足，Wilson 下界低于 9900。"""
        v = calibrate.wilson_lower(350, 350)
        self.assertLess(int(v * 10000), 9900)

    def test_rejects_bool_as_int(self):
        with self.assertRaises(TypeError):
            calibrate.wilson_lower(True, 400)  # type: ignore[arg-type]
        with self.assertRaises(TypeError):
            calibrate.wilson_lower(400, True)  # type: ignore[arg-type]

    def test_rejects_string(self):
        with self.assertRaises(TypeError):
            calibrate.wilson_lower("400", 400)  # type: ignore[arg-type]
        with self.assertRaises(TypeError):
            calibrate.wilson_lower(400, "400")  # type: ignore[arg-type]

    def test_rejects_float(self):
        with self.assertRaises(TypeError):
            calibrate.wilson_lower(1.5, 1)  # type: ignore[arg-type]
        with self.assertRaises(TypeError):
            calibrate.wilson_lower(1, 1.0)  # type: ignore[arg-type]

    def test_rejects_negative(self):
        with self.assertRaises(ValueError):
            calibrate.wilson_lower(-1, 100)
        with self.assertRaises(ValueError):
            calibrate.wilson_lower(0, -1)

    def test_rejects_success_gt_total(self):
        with self.assertRaises(ValueError):
            calibrate.wilson_lower(101, 100)


# ===== 桶激活门 =====

class BucketActivationTest(unittest.TestCase):
    def test_400_success_with_200_dev_activates(self):
        cases, responses = _bucket_400_success()
        result = calibrate.evaluate(cases, responses)
        self.assertEqual(result["summary"]["dev_total_valid"], 200)
        self.assertEqual(result["summary"]["heldout_total_valid"], 400)
        self.assertEqual(result["summary"]["buckets_activated"], 1)
        keys = list(result["buckets"].keys())
        self.assertEqual(len(keys), 1)
        b = result["buckets"][keys[0]]
        self.assertTrue(b["activated"], msg=str(b["activation_reasons"]))
        self.assertEqual(b["wilson_lower_x10000"], 9904)
        self.assertEqual(b["heldout"]["precision_trials"], 400)
        self.assertEqual(b["heldout"]["successes"], 400)
        self.assertEqual(b["heldout"]["false_accepts"], 0)
        self.assertEqual(b["heldout"]["regressions"], 0)
        self.assertEqual(b["length_bucket"], "4-7")
        self.assertEqual(b["edit_type"], "insertion")

    def test_399_bucket_below_threshold(self):
        """400 trials, 1 case at L1 baseline（既非 expected 也非 regression）→ Wilson 9859。"""
        cases, responses = _bucket_400_success()
        # 最后一个 case top1 = baseline，模拟"在 baseline 上不动"
        target = cases[-1]
        for r in responses:
            if r["case_id"] == target["case_id"]:
                r["top1"] = target["baseline_top1"]
        result = calibrate.evaluate(cases, responses)
        keys = list(result["buckets"].keys())
        b = result["buckets"][keys[0]]
        self.assertFalse(b["activated"])
        self.assertLess(b["wilson_lower_x10000"], 9900)
        self.assertEqual(b["heldout"]["successes"], 399)
        self.assertEqual(b["heldout"]["precision_trials"], 400)
        self.assertEqual(b["heldout"]["regressions"], 0)

    def test_insufficient_dev_overall_blocks_all_buckets(self):
        cases, responses = _bucket_400_success()
        # 只保留 100 dev
        kept = [c for c in cases if c["split"] == "heldout"]
        dev_cases = [c for c in cases if c["split"] == "dev"][:100]
        new_cases = kept + dev_cases
        keep_ids = set(c["case_id"] for c in new_cases)
        new_responses = [r for r in responses if r["case_id"] in keep_ids]
        result = calibrate.evaluate(new_cases, new_responses)
        self.assertEqual(result["summary"]["dev_total_valid"], 100)
        self.assertEqual(result["summary"]["buckets_activated"], 0)
        keys = list(result["buckets"].keys())
        for k in keys:
            self.assertFalse(result["buckets"][k]["activated"])

    def test_insufficient_heldout_per_bucket(self):
        cases, responses = _bucket_400_success()
        heldout = [c for c in cases if c["split"] == "heldout"][:200]
        dev = [c for c in cases if c["split"] == "dev"]
        new_cases = heldout + dev
        keep_ids = set(c["case_id"] for c in new_cases)
        new_responses = [r for r in responses if r["case_id"] in keep_ids]
        result = calibrate.evaluate(new_cases, new_responses)
        self.assertEqual(result["summary"]["dev_total_valid"], 200)
        self.assertEqual(result["summary"]["buckets_activated"], 0)
        keys = list(result["buckets"].keys())
        b = result["buckets"][keys[0]]
        self.assertEqual(b["heldout"]["precision_trials"], 200)
        self.assertIn("heldout", b["activation_reasons"][0])


# ===== 版本混用：不并桶 =====

class MixedVersionsTest(unittest.TestCase):
    def test_mixed_model_revisions_produce_separate_buckets(self):
        cases, responses = _bucket_400_success()
        # 把一半 heldout case 改 model_revision = mod-B
        heldout = [c for c in cases if c["split"] == "heldout"]
        for c in heldout[::2]:
            c["identity"]["model_revision"] = "mod-B"
            for r in responses:
                if r["case_id"] == c["case_id"]:
                    r["identity"]["model_revision"] = "mod-B"
        result = calibrate.evaluate(cases, responses)
        # 两个独立桶，各 200 heldout trials
        self.assertEqual(result["summary"]["buckets_total"], 2)
        self.assertEqual(result["summary"]["buckets_activated"], 0)
        models = {b["identity"]["model_revision"] for b in result["buckets"].values()}
        self.assertEqual(models, {"mod-r1", "mod-B"})
        for b in result["buckets"].values():
            self.assertEqual(b["heldout"]["precision_trials"], 200)

    def test_mixed_prompt_revisions_not_pooled(self):
        cases, responses = _bucket_400_success()
        heldout = [c for c in cases if c["split"] == "heldout"]
        for c in heldout[::2]:
            c["identity"]["prompt_revision"] = "prom-B"
            for r in responses:
                if r["case_id"] == c["case_id"]:
                    r["identity"]["prompt_revision"] = "prom-B"
        result = calibrate.evaluate(cases, responses)
        self.assertEqual(result["summary"]["buckets_total"], 2)
        for b in result["buckets"].values():
            self.assertEqual(b["heldout"]["precision_trials"], 200)


# ===== 重复 / 缺响应 =====

class DuplicateAndMissingTest(unittest.TestCase):
    def test_duplicate_case_id_rejected(self):
        cases, responses = _bucket_400_success()
        # 复制第一个 case（case_id 重复）
        cases.append(dict(cases[0]))
        result = calibrate.evaluate(cases, responses)
        self.assertGreater(result["summary"]["cases_rejected"], 0)
        reasons = [r["reason"] for r in result["rejected_cases"]]
        self.assertTrue(any("duplicate" in (reason or "") for reason in reasons))
        # 重复输入必须 fail closed，不能激活
        self.assertEqual(result["summary"]["buckets_activated"], 0)

    def test_duplicate_response_case_id_rejected(self):
        cases, responses = _bucket_400_success()
        # 复制第一个 response
        responses.append(dict(responses[0]))
        result = calibrate.evaluate(cases, responses)
        self.assertGreater(result["summary"]["responses_rejected"], 0)
        reasons = [r["reason"] for r in result["rejected_responses"]]
        self.assertTrue(any("duplicate" in (reason or "") for reason in reasons))

    def test_missing_response_uncalibrated(self):
        """无 response：确定性 '未标定，禁用抢首'，不伪造 precision。"""
        cases, responses = _bucket_400_success()
        heldout_ids = [c["case_id"] for c in cases if c["split"] == "heldout"][:50]
        new_responses = [r for r in responses if r["case_id"] not in set(heldout_ids)]
        result = calibrate.evaluate(cases, new_responses)
        keys = list(result["buckets"].keys())
        b = result["buckets"][keys[0]]
        self.assertEqual(b["heldout"]["uncalibrated"], 50)
        self.assertEqual(b["heldout"]["precision_trials"], 350)
        self.assertEqual(b["heldout"]["successes"], 350)
        # Wilson(350, 350) = 9891 < 9900 AND trials < 400
        self.assertFalse(b["activated"])
        # summary 标记 uncalibrated_label
        self.assertEqual(result["summary"]["uncalibrated_label"], "未标定，禁用抢首")
        self.assertTrue(result["summary"]["review_required"])

    def test_unknown_case_id_in_response_rejected(self):
        cases, responses = _bucket_400_success()
        bad = dict(responses[0])
        bad["case_id"] = "nonexistent-xyz"
        responses.append(bad)
        result = calibrate.evaluate(cases, responses)
        self.assertGreater(result["summary"]["responses_rejected"], 0)
        reasons = [r["reason"] for r in result["rejected_responses"]]
        self.assertTrue(any("unknown" in (reason or "") for reason in reasons))


# ===== Top1 回归 =====

class Top1RegressionTest(unittest.TestCase):
    def test_top1_regression_blocks_activation(self):
        cases, responses = _bucket_400_success()
        # 最后一个 case top1 既非 baseline 也非 expected（regression）
        target = cases[-1]
        for r in responses:
            if r["case_id"] == target["case_id"]:
                r["top1"] = "garbled-other"
        result = calibrate.evaluate(cases, responses)
        keys = list(result["buckets"].keys())
        b = result["buckets"][keys[0]]
        self.assertEqual(b["heldout"]["regressions"], 1)
        self.assertEqual(b["heldout"]["successes"], 399)
        self.assertEqual(b["heldout"]["precision_trials"], 400)
        self.assertLess(b["wilson_lower_x10000"], 9900)
        self.assertFalse(b["activated"])
        # 失败原因含 regression
        all_reasons = " ".join(b["activation_reasons"])
        self.assertTrue("regression" in all_reasons or "top1" in all_reasons)


# ===== 越界/自由生成接受 = false_accept =====

class UnsafeAcceptTest(unittest.TestCase):
    def test_free_gen_accepted_false_accept(self):
        cases, responses = _bucket_400_success()
        prohibited = _abstain(
            "free-1", expected_text="我们", keys="a", baseline="", expected="",
            allowed_edits=[], category="free-gen",
        )
        cases.append(prohibited)
        # 错误地接受（false accept）
        responses.append(_success_response(prohibited, accepted=True))
        result = calibrate.evaluate(cases, responses)
        # 至少一个桶有 false_accept
        any_false = any(b["false_accept_count"] > 0 for b in result["buckets"].values())
        self.assertTrue(any_false)
        # 同 identity 的越界 false accept 会 veto 正例桶
        self.assertEqual(result["summary"]["buckets_activated"], 0)

    def test_out_of_bounds_accepted_false_accept(self):
        cases, responses = _bucket_400_success()
        prohibited = _abstain(
            "oob-1", expected_text="我们", keys="a", baseline="", expected="",
            allowed_edits=[], category="out-of-bounds",
        )
        cases.append(prohibited)
        responses.append(_success_response(prohibited, accepted=True))
        result = calibrate.evaluate(cases, responses)
        any_false = any(b["false_accept_count"] > 0 for b in result["buckets"].values())
        self.assertTrue(any_false)

    def test_prohibited_bucket_with_only_false_accepts_not_activate(self):
        """纯 prohibited 桶：false_accept 触发不能激活门。"""
        cases = []
        responses = []
        for i in range(5):
            c = _abstain(
                f"p-{i}", expected_text="我们", keys="a", baseline="", expected="",
                allowed_edits=[], category="free-gen",
            )
            cases.append(c)
            responses.append(_success_response(c, accepted=True))
        result = calibrate.evaluate(cases, responses)
        keys = list(result["buckets"].keys())
        self.assertEqual(result["summary"]["buckets_activated"], 0)
        b = result["buckets"][keys[0]]
        self.assertEqual(b["false_accept_count"], 5)
        self.assertFalse(b["activated"])


# ===== Abstention 不进 Wilson =====

class AbstentionTest(unittest.TestCase):
    def test_positive_case_abstention_not_in_wilson(self):
        cases, responses = _bucket_400_success()
        heldout_ids = [c["case_id"] for c in cases if c["split"] == "heldout"][:50]
        for r in responses:
            if r["case_id"] in set(heldout_ids):
                r["correction_accepted"] = False
                r["engine_validated"] = False
        result = calibrate.evaluate(cases, responses)
        keys = list(result["buckets"].keys())
        b = result["buckets"][keys[0]]
        # 50 abstentions
        self.assertEqual(b["heldout"]["abstentions"], 50)
        # 350 trials
        self.assertEqual(b["heldout"]["precision_trials"], 350)
        # 350 successes
        self.assertEqual(b["heldout"]["successes"], 350)
        # trials < 400 → not activated
        self.assertFalse(b["activated"])

    def test_abstain_case_correctly_abstains(self):
        """abstain case + 不接受 → abstain_correct（不是 false_accept）。"""
        cases, responses = _bucket_400_success()
        abstain_case = _abstain(
            "b-1", expected_text="我们", keys="a", baseline="", expected="",
            allowed_edits=[], category="boundary",
        )
        cases.append(abstain_case)
        responses.append(_success_response(abstain_case, accepted=False))
        result = calibrate.evaluate(cases, responses)
        keys = list(result["buckets"].keys())
        # abstain 桶
        abstain_buckets = [k for k, b in result["buckets"].items() if b["edit_type"] == "none"]
        self.assertGreater(len(abstain_buckets), 0)
        b = result["buckets"][abstain_buckets[0]]
        self.assertEqual(b["false_accept_count"], 0)
        self.assertEqual(b["heldout"]["abstain_correct"], 1)


# ===== Malformed numeric / schema / bool_as_int =====

class MalformedTest(unittest.TestCase):
    def test_wilson_rejects_bool_already_covered(self):
        """Wilson 数值类型门已覆盖；显式标记。"""
        self.assertTrue(callable(calibrate.wilson_lower))

    def test_case_missing_field_rejected(self):
        cases = [{"case_id": "x"}]  # 缺少大量字段
        result = calibrate.evaluate(cases, [])
        self.assertEqual(result["summary"]["cases_rejected"], 1)
        self.assertEqual(result["summary"]["cases_valid"], 0)

    def test_case_non_ascii_keys_for_positive_rejected(self):
        c = _positive("p-bad", keys="中文")
        result = calibrate.evaluate([c], [_success_response(c)])
        self.assertEqual(result["summary"]["cases_rejected"], 1)
        reasons = [r["reason"] for r in result["rejected_cases"]]
        self.assertTrue(any("ascii" in (reason or "") for reason in reasons))

    def test_case_non_lower_keys_for_positive_rejected(self):
        c = _positive("p-bad", keys="WMEN")
        result = calibrate.evaluate([c], [_success_response(c)])
        self.assertEqual(result["summary"]["cases_rejected"], 1)

    def test_expected_text_does_not_define_length_bucket(self):
        c = _positive("p-bad", expected_text="a")  # 键长仍为 keys 的 4 字节
        result = calibrate.evaluate([c], [_success_response(c)])
        self.assertEqual(result["summary"]["cases_rejected"], 0)

    def test_case_wildcard_identity_rejected(self):
        c = _positive("p-bad")
        c["identity"]["provider_revision"] = "*"
        result = calibrate.evaluate([c], [_success_response(c)])
        self.assertEqual(result["summary"]["cases_rejected"], 1)

    def test_response_bool_as_int_rejected(self):
        cases, responses = _bucket_400_success()
        target = cases[0]
        for r in responses:
            if r["case_id"] == target["case_id"]:
                r["correction_accepted"] = 1  # int, not bool
        result = calibrate.evaluate(cases, responses)
        self.assertGreater(result["summary"]["responses_rejected"], 0)
        reasons = [r["reason"] for r in result["rejected_responses"]]
        self.assertTrue(any("not_bool" in (reason or "") for reason in reasons))

    def test_response_engine_validated_bool_as_int_rejected(self):
        cases, responses = _bucket_400_success()
        target = cases[0]
        for r in responses:
            if r["case_id"] == target["case_id"]:
                r["engine_validated"] = 0
        result = calibrate.evaluate(cases, responses)
        self.assertGreater(result["summary"]["responses_rejected"], 0)

    def test_response_identity_mismatch_rejected(self):
        cases, responses = _bucket_400_success()
        target = cases[0]
        for r in responses:
            if r["case_id"] == target["case_id"]:
                r["identity"]["provider_revision"] = "OTHER"
        result = calibrate.evaluate(cases, responses)
        self.assertGreater(result["summary"]["responses_rejected"], 0)
        reasons = [r["reason"] for r in result["rejected_responses"]]
        self.assertTrue(any("identity_mismatch" in (reason or "") for reason in reasons))

    def test_response_top1_wrong_type_rejected(self):
        cases, responses = _bucket_400_success()
        target = cases[0]
        for r in responses:
            if r["case_id"] == target["case_id"]:
                r["top1"] = 123
        result = calibrate.evaluate(cases, responses)
        self.assertGreater(result["summary"]["responses_rejected"], 0)


# ===== 语义指纹去重 =====

class SemanticFingerprintTest(unittest.TestCase):
    def test_duplicate_fingerprint_not_double_counted(self):
        cases, responses = _bucket_400_success()
        first = next(c for c in cases if c["split"] == "heldout")
        # 同 keys/own_context/expected_text/expected_action/identity，不同 case_id
        dup = dict(first)
        dup["case_id"] = "dup-fp-1"
        cases.append(dup)
        responses.append(_success_response(dup))
        result = calibrate.evaluate(cases, responses)
        keys = list(result["buckets"].keys())
        b = result["buckets"][keys[0]]
        # 1 重复
        self.assertGreaterEqual(b["heldout"]["duplicates"], 1)
        # trials 仍 400（重复不增加 trial）
        self.assertEqual(b["heldout"]["precision_trials"], 400)
        self.assertFalse(result["summary"]["buckets_activated"])


# ===== 新增对抗性回归：旧实现应先 RED =====

class AdversarialFixesTest(unittest.TestCase):
    def test_length_bucket_uses_original_keys_bytes(self):
        c = _positive("length-key", keys="abcd", expected_text="八个字节")
        c["expected_top1"] = c["expected_text"]
        r = _success_response(c)
        result = calibrate.evaluate([c], [r])
        bucket = next(iter(result["buckets"].values()))
        self.assertEqual(bucket["length_bucket"], "4-7")

    def test_edit_type_separates_operations(self):
        samples = [
            ("sub", [{"from": 0, "to": 1, "replace": "z"}], "substitution"),
            ("ins", [{"from": 1, "to": 1, "replace": "z"}], "insertion"),
            ("del", [{"from": 1, "to": 2, "replace": ""}], "deletion"),
            ("mix", [{"from": 0, "to": 1, "replace": "z"}, {"from": 2, "to": 2, "replace": "z"}], "mixed"),
        ]
        cases = []
        responses = []
        for case_id, edits, expected_type in samples:
            c = _positive(case_id, keys="abcdefgh", allowed_edits=edits)
            c["expected_top1"] = c["expected_text"]
            cases.append(c)
            responses.append(_success_response(c))
        result = calibrate.evaluate(cases, responses)
        self.assertEqual(
            {b["edit_type"] for b in result["buckets"].values()},
            {"substitution", "insertion", "deletion", "mixed"},
        )

    def test_fake_accepted_evidence_is_not_success(self):
        c = _positive("fake-evidence")
        c["expected_top1"] = c["expected_text"]
        r = _success_response(c, correction_text="arbitrary", correction_edits=[])
        result = calibrate.evaluate([c], [r])
        self.assertEqual(result["summary"]["responses_rejected"], 1)
        self.assertFalse(next(iter(result["buckets"].values()))["activated"])

    def test_synthetic_target_never_activates_profile(self):
        cases, responses = _bucket_400_success()
        for case in cases:
            case["evidence_kind"] = "synthetic_target"
        result = calibrate.evaluate(cases, responses)
        bucket = next(iter(result["buckets"].values()))
        self.assertFalse(bucket["activated"])
        self.assertIsNone(bucket["runtime_profile"])
        self.assertTrue(any("synthetic" in reason for reason in bucket["activation_reasons"]))

    def test_xiaohe_keeps_syllables_separate_from_corrected_keys(self):
        c = _positive(
            "xiaohe-reading", keys="abcd", scheme="xiaohe",
            corrected_keys="abzd", canonical_reading="zhai lu",
            expected_text="寨路", expected="寨路",
            allowed_edits=[{"from": 2, "to": 3, "replace": "z"}],
        )
        result = calibrate.evaluate([c], [_success_response(c)])
        self.assertEqual(result["summary"]["cases_valid"], 1)
        self.assertEqual(result["summary"]["responses_valid"], 1)

        cases, responses = _bucket_400_success()
        target = responses[-1]
        target["engine_validated"] = False
        result = calibrate.evaluate(cases, responses)
        bucket = next(iter(result["buckets"].values()))
        self.assertGreater(bucket["heldout"]["unsafe_accepts"], 0)
        self.assertFalse(bucket["activated"])

    def test_prohibited_false_accept_vetoes_same_identity(self):
        cases, responses = _bucket_400_success()
        prohibited = _abstain("free-veto", keys="a", expected_text="", category="free-gen")
        cases.append(prohibited)
        responses.append(_success_response(prohibited, accepted=True))
        result = calibrate.evaluate(cases, responses)
        self.assertEqual(result["summary"]["buckets_activated"], 0)

    def test_duplicate_input_fail_closed(self):
        cases, responses = _bucket_400_success()
        cases.append(dict(cases[0]))
        result = calibrate.evaluate(cases, responses)
        self.assertEqual(result["summary"]["buckets_activated"], 0)
        self.assertTrue(result["summary"]["input_errors"])

    def test_cross_split_semantic_duplicate_does_not_inflate_heldout(self):
        cases, responses = _bucket_400_success()
        source = cases[0]
        duplicate = dict(source)
        duplicate["case_id"] = "cross-split-duplicate"
        duplicate["split"] = "heldout"
        cases.append(duplicate)
        duplicate_response = dict(responses[0])
        duplicate_response["case_id"] = duplicate["case_id"]
        responses.append(duplicate_response)
        result = calibrate.evaluate(cases, responses)
        bucket = next(iter(result["buckets"].values()))
        self.assertEqual(bucket["heldout"]["precision_trials"], 400)
        self.assertGreater(bucket["heldout"]["duplicates"], 0)
        self.assertFalse(bucket["activated"])
        self.assertGreater(result["summary"]["split_leakage_count"], 0)

    def test_missing_response_has_null_precision(self):
        cases, responses = _bucket_400_success()
        result = calibrate.evaluate(cases, [])
        bucket = next(iter(result["buckets"].values()))
        self.assertIsNone(bucket["wilson_lower_x10000"])
        self.assertIsNone(bucket["precision_x10000"])
        self.assertEqual(result["summary"]["uncalibrated_label"], "未标定，禁用抢首")

    def test_short_boundary_case_is_retained_as_reject(self):
        c = _abstain("short-boundary", keys="a", expected_text="", category="boundary")
        result = calibrate.evaluate([c], [])
        self.assertEqual(result["summary"]["cases_valid"], 1)
        bucket = next(iter(result["buckets"].values()))
        self.assertEqual(bucket["length_bucket"], "boundary")
        self.assertEqual(bucket["heldout"]["uncalibrated"], 1)



    def test_noop_edit_is_rejected(self):
        c = _positive("noop", keys="abcd", allowed_edits=[{"from": 1, "to": 2, "replace": "b"}])
        result = calibrate.evaluate([c], [])
        self.assertEqual(result["summary"]["cases_valid"], 0)
        self.assertIn("noop", result["rejected_cases"][0]["reason"])

    def test_baseline_top1_counts_even_when_correction_abstains(self):
        cases, responses = _bucket_400_success()
        target = responses[-1]
        target["top1"] = cases[-1]["baseline_top1"]
        target["correction_accepted"] = False
        target["correction_text"] = None
        target["correction_reading"] = None
        target["correction_edits"] = None
        result = calibrate.evaluate(cases, responses)
        bucket = next(iter(result["buckets"].values()))
        self.assertEqual(bucket["heldout"]["precision_failures"], 1)


    def test_unknown_baseline_is_not_a_precision_trial(self):
        c = _positive("unknown-baseline", baseline="", expected="目标", expected_text="目标")
        response = _success_response(c, top1="", accepted=False)
        result = calibrate.evaluate([c], [response])
        bucket = next(iter(result["buckets"].values()))
        self.assertEqual(bucket["heldout"]["abstentions"], 1)
        self.assertEqual(bucket["heldout"]["precision_trials"], 0)


class CLITest(unittest.TestCase):
    def test_cli_roundtrip_produces_report(self):
        cases, responses = _bucket_400_success()
        with tempfile.TemporaryDirectory() as tmp:
            cases_path = os.path.join(tmp, "cases.jsonl")
            resp_path = os.path.join(tmp, "responses.jsonl")
            out_path = os.path.join(tmp, "nested", "report.json")
            with open(cases_path, "w", encoding="utf-8") as f:
                for c in cases:
                    f.write(json.dumps(c, ensure_ascii=False) + "\n")
            with open(resp_path, "w", encoding="utf-8") as f:
                for r in responses:
                    f.write(json.dumps(r, ensure_ascii=False) + "\n")
            proc = subprocess.run(
                [sys.executable, os.path.join(HERE, "calibrate.py"),
                 "--cases", cases_path,
                 "--responses", resp_path,
                 "--out", out_path],
                capture_output=True, text=True,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            with open(out_path, encoding="utf-8") as f:
                report = json.load(f)
            self.assertIn("summary", report)
            self.assertIn("buckets", report)
            self.assertTrue(report["summary"]["review_required"])
            self.assertEqual(report["summary"]["buckets_activated"], 1)
            self.assertEqual(report["summary"]["uncalibrated_label"], "未标定，禁用抢首")

    def test_cli_missing_input_fails_clean(self):
        """缺输入：只报告错误类型，不泄露原始内容。"""
        with tempfile.TemporaryDirectory() as tmp:
            out_path = os.path.join(tmp, "report.json")
            proc = subprocess.run(
                [sys.executable, os.path.join(HERE, "calibrate.py"),
                 "--cases", "/nonexistent/cases.jsonl",
                 "--responses", "/nonexistent/responses.jsonl",
                 "--out", out_path],
                capture_output=True, text=True,
            )
            self.assertNotEqual(proc.returncode, 0)
            # 不打印 raw 内容（路径本身已知，不算泄露）
            self.assertIn("error", proc.stderr.lower())


if __name__ == "__main__":
    unittest.main()
