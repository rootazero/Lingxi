"""冻结网格、有限外扩与基于整数指标的选择。"""
from dataclasses import dataclass, field
from fractions import Fraction
from itertools import product
from .models import RunConfig
from .tuning import validate_tunes, validate_learner

GRIDS = {
    "abbrev_penalty": [-.69,-1.4,-2.5,-3.5,-4.6,-6.9],
    "partial_penalty": [-.69,-1.5,-3,-4.6,-6.9],
    "fuzzy_penalty": [-.35,-.69,-1,-1.4,-2,-3,-4.6],
    "correction_penalty": [-1.4,-2.3,-3,-4.6,-6.9],
    "personal_k": [8,32,64,200,512], "personal_mu_cap": [.1,.2,.3,.4,.5]}
DEFAULTS = {"abbrev_penalty":-3.5,"partial_penalty":-3,"fuzzy_penalty":-1.4,
            "correction_penalty":-3,"personal_k":8,"personal_mu_cap":.5}


@dataclass(frozen=True)
class ScanConfig:
    kind: str
    datasets: tuple[str, ...]
    schemes: tuple[str, ...]
    axis: str = "abbrev_penalty"
    learning_mode: str = "cold"
    engine_tunes: dict = field(default_factory=dict)
    learner_config: dict = field(default_factory=dict)
    seed: int = 20260930


@dataclass(frozen=True)
class ScanResult:
    values: dict
    clean_matched: int
    clean_ref_chars: int
    target_matched: int
    target_exact: int
    cross_matched: int | None = None
    cross_ref_chars: int | None = None
    clean_by_scheme: dict = field(default_factory=dict)
    cross_by_scheme: dict = field(default_factory=dict)


@dataclass(frozen=True)
class Selection:
    values: dict
    reason: str


def expand_grid(config):
    validate_tunes(config.engine_tunes)
    validate_learner(config.learner_config)
    if config.kind == "spelling":
        if config.axis not in GRIDS or not config.axis.endswith("_penalty"):
            raise ValueError("unknown spelling axis")
        values = [{config.axis:v} for v in GRIDS[config.axis]]
    elif config.kind == "learning" and config.learning_mode == "learn":
        values = [dict(personal_k=k,personal_mu_cap=mu) for k,mu in product(GRIDS["personal_k"],GRIDS["personal_mu_cap"])]
    else:
        raise ValueError("learning grid requires teach/reopen protocol")
    runs = []
    for value, dataset, scheme in product(values, config.datasets, config.schemes):
        engine = config.engine_tunes | (value if config.kind == "spelling" else {})
        learner = config.learner_config | (value if config.kind == "learning" else {})
        runs.append(RunConfig(dataset,scheme,config.learning_mode,engine,learner,config.seed))
    return runs


def extensions(axis, scores):
    if axis not in GRIDS or len(scores) < 2 or len(set(scores.values())) == 1:
        return []
    if axis == "personal_mu_cap":
        return []
    if axis == "personal_k":
        ordered = sorted(scores)
        if scores[ordered[-1]] <= max(scores[v] for v in ordered[:-1]):
            return []
        return [next_value] if (next_value := next((v for v in (1024,2048) if v > ordered[-1]), None)) else []
    ordered = sorted(scores, reverse=True)
    best = max(scores.values())
    if scores[ordered[0]] == best and 0 not in scores:
        return [0]
    monotonic = all(scores[a] <= scores[b] for a,b in zip(ordered,ordered[1:]))
    if monotonic and scores[ordered[-1]] > scores[ordered[-2]]:
        return [v for v in (-9.2,-11.5) if v < ordered[-1]][:1]
    return []


def _distance(values, defaults):
    if "personal_k" in defaults:
        return (abs(values["personal_mu_cap"]-defaults["personal_mu_cap"]),
                abs(values["personal_k"]-defaults["personal_k"]),values["personal_k"],values["personal_mu_cap"])
    names = sorted(defaults)
    return (sum(abs(values[n]-defaults[n]) for n in names), *(values[n] for n in names))


def _clean_ok(result, baseline):
    if result.clean_ref_chars != baseline.clean_ref_chars:
        raise ValueError("clean input coverage changed between configurations")
    if set(result.clean_by_scheme) != set(baseline.clean_by_scheme):
        raise ValueError("clean scheme coverage changed")
    for scheme, before in baseline.clean_by_scheme.items():
        after = result.clean_by_scheme[scheme]
        if after['ref_chars'] != before['ref_chars']:
            raise ValueError("clean scheme input coverage changed")
        if after['matched'] < before['matched']:
            return False
    return result.clean_matched >= baseline.clean_matched


def _cross_ok(result, baseline):
    if not result.cross_ref_chars or not baseline.cross_ref_chars:
        return False
    if result.cross_ref_chars != baseline.cross_ref_chars:
        raise ValueError('cross-domain input coverage changed')
    if set(result.cross_by_scheme) != set(baseline.cross_by_scheme):
        raise ValueError('cross-domain scheme coverage changed')
    groups=[({'matched':result.cross_matched,'ref_chars':result.cross_ref_chars},
             {'matched':baseline.cross_matched,'ref_chars':baseline.cross_ref_chars})]
    groups += [(result.cross_by_scheme[s],before) for s,before in baseline.cross_by_scheme.items()]
    for after,before in groups:
        if not before['ref_chars'] or after['ref_chars'] != before['ref_chars']:
            raise ValueError('cross-domain scheme input coverage changed')
        if Fraction(before['matched']-after['matched'],before['ref_chars']) > Fraction(1,250):
            return False
    return True


def choose_candidate(results, defaults, *, baseline=None, combination_valid=True, cross_baseline=None):
    if not combination_valid:
        return Selection(defaults,"combination_failed")
    baseline = baseline or next((r for r in results if r.values == defaults), None)
    if baseline is None:
        raise ValueError("default baseline missing")
    if baseline.clean_ref_chars <= 0 or any(r.clean_ref_chars <= 0 for r in results):
        raise ValueError("clean control has zero evaluated samples")
    eligible = []
    for result in results:
        if not _clean_ok(result,baseline):
            continue
        if "personal_k" in defaults:
            if not _cross_ok(result,cross_baseline or baseline):
                continue
        eligible.append(result)
    if not eligible:
        return Selection(defaults,"no_eligible_configuration")
    default_eligible=any(r.values==defaults for r in eligible)
    if default_eligible and len({(r.target_matched,r.target_exact) for r in eligible}) == 1:
        return Selection(defaults,"no_difference")
    best = min(eligible,key=lambda r:(-r.target_matched,-r.target_exact,*_distance(r.values,defaults)))
    return Selection(best.values,"development_candidate" if best.values != defaults else "default_best")
