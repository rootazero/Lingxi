"""CLI 配置契约；正式参数验证仍由 EngineConfig/LearnerConfig 承接。"""
import math

COUNTS = {"max_keys": 65535, "max_word_syllables": 8,
          **{name: 2**64-1 for name in ("max_candidates", "max_paths_per_start", "beam_width",
              "span_candidates", "abbrev_span_candidates", "completion_min_syllables", "completion_candidates")}}
PENALTIES = {"backoff_penalty", "abbrev_penalty", "partial_penalty", "fuzzy_penalty", "correction_penalty"}
SCORES = {"placeholder_score", "user_unigram_floor"}
FLAGS = {"correction_enabled", *("fuzzy_"+r for r in ("z_zh","c_ch","s_sh","n_l","f_h","r_l","an_ang","en_eng","in_ing","ian_iang","uan_uang"))}


def number(value):
    if isinstance(value, bool) or not isinstance(value, (int, float, str)):
        raise ValueError("expected finite numeric parameter")
    try:
        parsed = float(value)
    except (ValueError, OverflowError) as error:
        raise ValueError("expected finite numeric parameter") from error
    if not math.isfinite(parsed):
        raise ValueError("non-finite parameter")
    return parsed


def validate_tunes(tunes):
    if not isinstance(tunes, dict):
        raise ValueError("engine_tunes must be an object")
    for name, value in tunes.items():
        parsed = number(value)
        if name in COUNTS:
            if str(value).isdigit() is False or not 1 <= parsed <= COUNTS[name]:
                raise ValueError(f"invalid count {name}")
        elif name in FLAGS:
            if str(value) not in ("0", "1"):
                raise ValueError(f"flag {name} requires 0 or 1")
        elif name in PENALTIES:
            if parsed > 0:
                raise ValueError(f"positive penalty {name}")
        elif name not in SCORES:
            raise ValueError(f"unknown engine tunable: {name}")
    return tunes


def validate_learner(value):
    if not isinstance(value, dict) or value.keys() - {"personal_k", "personal_mu_cap"}:
        raise ValueError("unknown learner_config field")
    if any(type(v) not in (int,float) for v in value.values()):
        raise ValueError("learner_config requires numeric JSON values")
    if "personal_k" in value and number(value["personal_k"]) <= 0:
        raise ValueError("personal_k must be >0")
    if "personal_mu_cap" in value and not 0 <= number(value["personal_mu_cap"]) <= 1:
        raise ValueError("personal_mu_cap must be in 0..1")
    return value
