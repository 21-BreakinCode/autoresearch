"""Input checks of ar_loop init, and the rules for a gain and for headroom. loop.py uses them."""
import os

from eval_check import fail_with, plain_number

METHODS = ("shell", "judge", "composite")
DIRECTIONS = ("higher_is_better", "lower_is_better")
DEFAULT_BATCH_SIZE = 4
# Candidates in total, and candidates in a row without a keep.
SINGLE_LIMITS = (10, 3)
BATCH_LIMITS = (12, 8)


def is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def check_metric(metric):
    if not isinstance(metric, dict) or not metric.get("name"):
        fail_with("ar_loop init", "each metric needs a name")
    if metric.get("direction") not in DIRECTIONS:
        fail_with("ar_loop init", f"metric {metric['name']}: direction must be one of {', '.join(DIRECTIONS)}")
    for key in ("target", "limit"):
        if metric.get(key) is not None and not is_number(metric[key]):
            fail_with("ar_loop init", f"metric {metric['name']}: {key} must be a number")


def check_target(path, eval_files):
    absolute = os.path.realpath(path)
    root = os.path.realpath(os.getcwd())
    if os.path.isabs(path) or os.path.commonpath([root, absolute]) != root:
        fail_with("ar_loop init", f"target {path} must be a path inside {root}")
    if not os.path.isfile(path):
        fail_with("ar_loop init", f"target {path} is not a file")
    if absolute in [os.path.realpath(eval_file) for eval_file in eval_files]:
        fail_with("ar_loop init", f"target {path} is an eval file. An edit to the eval changes the score, not the target.")


def positive_integer(config, key, default):
    value = config.get(key, default)
    if not isinstance(value, int) or isinstance(value, bool) or value < 1:
        fail_with("ar_loop init", f"{key} must be a whole number of 1 or more")
    return value


def checked_config(raw):
    method = raw.get("method")
    if method not in METHODS:
        fail_with("ar_loop init", f"method must be one of {', '.join(METHODS)}")
    metrics, targets, eval_files = raw.get("metrics") or [], raw.get("targets") or [], raw.get("eval_files") or []
    if method != "judge" and not (raw.get("command") and metrics):
        fail_with("ar_loop init", f"method {method} needs a command and at least one metric")
    if method != "shell" and not raw.get("criteria"):
        fail_with("ar_loop init", f"method {method} needs criteria for the judges")
    if not targets:
        fail_with("ar_loop init", "name at least one target file")
    for metric in metrics:
        check_metric(metric)
    for path in targets:
        check_target(path, eval_files)
    min_delta = raw.get("min_delta") or 0
    if not is_number(min_delta) or min_delta < 0:
        fail_with("ar_loop init", "min_delta must be a number of 0 or more")
    size_caps = raw.get("size_caps") or {}
    for path, cap in size_caps.items():
        if path not in targets or not is_number(cap):
            fail_with("ar_loop init", f"size cap {path}: name a target file and a number of bytes")
    batch_size = positive_integer(raw, "batch_size", DEFAULT_BATCH_SIZE)
    max_iterations, discard_limit = SINGLE_LIMITS if batch_size == 1 else BATCH_LIMITS
    return {
        "max_iterations": positive_integer(raw, "max_iterations", max_iterations),
        "consecutive_non_improvements_limit":
            positive_integer(raw, "consecutive_non_improvements_limit", discard_limit),
        "batch_size": batch_size,
        "min_delta": min_delta,
        "eval_method": method,
        "eval_command": raw.get("command") or "",
        "screen_command": raw.get("screen_command") or "",
        "llm_judge_criteria": raw.get("criteria") or "",
        "metrics": metrics if method != "judge" else [],
        "targets": targets,
        "size_caps": size_caps,
    }


def gain(metric, new_score, old_score):
    difference = new_score - old_score
    return round(difference if metric["direction"] == "higher_is_better" else -difference, 6)


def meets_target(metric, score):
    return score is not None and gain(metric, score, metric["target"]) >= 0


def no_headroom_reason(config, scores):
    """Why no candidate can be kept from here, or None when one can."""
    metrics = config["metrics"]
    if not metrics:
        return None
    with_target = [metric for metric in metrics if metric.get("target") is not None]
    if with_target and all(meets_target(metric, scores.get(metric["name"])) for metric in with_target):
        return "every metric meets its target"
    primary = metrics[0]
    if primary.get("limit") is None:
        return None
    best_possible = gain(primary, primary["limit"], scores[primary["name"]])
    if best_possible <= config["min_delta"]:
        return (f"the best possible gain in {primary['name']} is {plain_number(best_possible)}, "
                f"and a keep needs more than {plain_number(config['min_delta'])}")
    return None
