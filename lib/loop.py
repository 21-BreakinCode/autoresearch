"""The fixed-rule work of the improve loop. loop.sh runs it as `ar_loop <command>`.

  init      JSON config on stdin: baseline, fingerprint, headroom gate
  run       JSON list of candidates on stdin: evaluate one batch
  continue  go on with a batch that ran out of call time
  judged    <judge id>:<verdict>... : apply the votes of blind judges
  research  JSON {"query", "urls", "learned"} on stdin: log a research note
  stop      <paused|error|complete> <reason>: mark a stop on the dashboard
  restore   put the last kept version back into the target files
  status    print the state and the history

Every command prints one JSON object. Its "next" field says what to do:
propose, continue, judge, or stop.

The model proposes candidates and judges vote. Everything else is decided here.
"""
import json
import os
import shutil
import signal
import subprocess
import sys
import time
from datetime import datetime, timezone

from eval_check import changed_files, fail_with, plain_number, read_metric, write_fingerprint

STATE_DIR = ".autoresearch"
LOG_FILE = f"{STATE_DIR}/experiments.json"
BATCH_FILE = f"{STATE_DIR}/batch.json"
KEPT_DIR = f"{STATE_DIR}/snapshot"
CANDIDATES_DIR = f"{STATE_DIR}/candidates"
JUDGE_DIR = f"{STATE_DIR}/judge"
FINGERPRINT_FILE = f"{STATE_DIR}/eval-fingerprint.txt"
PROGRAM_FILE = f"{STATE_DIR}/program.md"
LIB_DIR = os.path.dirname(os.path.abspath(__file__))

METHODS = ("shell", "judge", "composite")
DIRECTIONS = ("higher_is_better", "lower_is_better")
STOP_STATUSES = ("paused", "error", "complete")
VERDICTS = ("A", "B", "tie", "error")
DEFAULT_BATCH_SIZE = 4
# Candidates in total, and candidates in a row without a keep.
SINGLE_LIMITS = (10, 3)
BATCH_LIMITS = (12, 8)
# A call of the Bash tool ends after 10 minutes, so a batch hands back before that.
CALL_SECONDS = float(os.environ.get("AR_LOOP_CALL_SECONDS", "480"))
NO_HEADROOM_EXIT = 3


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def read_json(path):
    with open(path) as handle:
        return json.load(handle)


def write_json(path, data):
    temporary = f"{path}.tmp"
    with open(temporary, "w") as handle:
        json.dump(data, handle, indent=2)
    os.replace(temporary, path)


def read_stdin(name):
    try:
        return json.load(sys.stdin)
    except ValueError as error:
        fail_with(name, f"stdin is not valid JSON: {error}")


def read_log():
    if not os.path.isfile(LOG_FILE):
        fail_with("ar_loop", f"no {LOG_FILE}. Run ar_loop init first.")
    return read_json(LOG_FILE)


def copy_into(source, target):
    os.makedirs(os.path.dirname(target) or ".", exist_ok=True)
    shutil.copy2(source, target)


def save_kept(targets):
    for path in targets:
        copy_into(path, os.path.join(KEPT_DIR, path))


def restore_kept(targets):
    for path in targets:
        copy_into(os.path.join(KEPT_DIR, path), path)


def same_content(first, second):
    with open(first, "rb") as one, open(second, "rb") as other:
        return one.read() == other.read()


def update_dashboard():
    done = subprocess.run(["bash", "-c", 'source "$1" && ar_dashboard_generate', "_",
                           os.path.join(LIB_DIR, "dashboard.sh")], capture_output=True, text=True)
    if done.returncode != 0:
        print(f"ar_loop: the dashboard was not updated: {done.stderr.strip()}", file=sys.stderr)


# --- config -----------------------------------------------------------------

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


# --- scores -----------------------------------------------------------------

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


def run_command(command):
    started = time.monotonic()
    done = subprocess.run(["bash", "-c", command], capture_output=True, text=True, errors="replace")
    return done.stdout + done.stderr, time.monotonic() - started


def evaluate(log, command):
    """Scores of every metric, or an error text. Counts the run and its time."""
    output, seconds = run_command(command)
    log["eval_runs"] = log.get("eval_runs", 0) + 1
    log["longest_eval_seconds"] = round(max(log.get("longest_eval_seconds", 0), seconds), 1)
    scores = {}
    for metric in log["config"]["metrics"]:
        value = read_metric(output, metric["name"])
        if value is None:
            last_lines = " | ".join(output.strip().splitlines()[-3:])
            return None, f"the eval printed no {metric['name']}: {last_lines[-300:]}"
        scores[metric["name"]] = plain_number(value)
    return scores, None


def experiments_of(log):
    return [entry for entry in log["iterations"] if entry["type"] == "experiment"]


# --- init -------------------------------------------------------------------

def init_command(_):
    raw = read_stdin("ar_loop init")
    config = checked_config(raw)
    for leftover in (KEPT_DIR, CANDIDATES_DIR, JUDGE_DIR):
        shutil.rmtree(leftover, ignore_errors=True)
    if os.path.exists(BATCH_FILE):
        os.remove(BATCH_FILE)
    os.makedirs(STATE_DIR, exist_ok=True)
    log = {"goal": raw.get("goal") or "", "baseline": None, "best": None, "iterations": [],
           "status": "initializing", "eval_runs": 0, "config": config}
    program = [PROGRAM_FILE] if os.path.isfile(PROGRAM_FILE) else []
    write_fingerprint(FINGERPRINT_FILE, (raw.get("eval_files") or []) + program)
    if config["eval_method"] == "judge":
        scores = {"better_votes": None}
    else:
        scores, error = evaluate(log, config["eval_command"])
        if error:
            fail_with("ar_loop init", f"baseline: {error}")
    save_kept(config["targets"])
    log["baseline"] = {"timestamp": now(), "scores": scores}
    log["best"] = scores
    reason = no_headroom_reason(config, scores)
    log["status"] = "complete" if reason else "running"
    if reason:
        log["stop_reason"] = f"not started: {reason}"
    write_json(LOG_FILE, log)
    update_dashboard()
    print_result(log, "stop" if reason else "propose", log.get("stop_reason"))
    sys.exit(NO_HEADROOM_EXIT if reason else 0)


# --- candidates -------------------------------------------------------------

def edited_text(kept_text, edit):
    if "content" in edit:
        return edit["content"], None
    old, new = edit.get("old"), edit.get("new")
    if not old or new is None:
        return None, "an edit needs content, or old and new"
    count = kept_text.count(old)
    if count != 1:
        return None, f"the old text occurs {count} times, it must occur once"
    return kept_text.replace(old, new), None


def candidate_path(number, path):
    return os.path.join(CANDIDATES_DIR, str(number), path)


def build_candidate(number, proposal, config):
    """Writes the candidate files. Returns why it cannot be evaluated, or None."""
    for path in config["targets"]:
        copy_into(os.path.join(KEPT_DIR, path), candidate_path(number, path))
    edits = proposal.get("edits") or []
    for edit in edits:
        path = edit.get("path")
        if path not in config["targets"]:
            return f"{path} is not a target file"
        with open(candidate_path(number, path), newline="") as handle:
            text, problem = edited_text(handle.read(), edit)
        if problem:
            return f"{path}: {problem}"
        with open(candidate_path(number, path), "w", newline="") as handle:
            handle.write(text)
    if all(same_content(candidate_path(number, path), os.path.join(KEPT_DIR, path)) for path in config["targets"]):
        return "it changes nothing"
    for path, cap in config["size_caps"].items():
        size = os.path.getsize(candidate_path(number, path))
        if size > cap:
            return f"over size cap: {path} is {size} bytes, the cap is {plain_number(cap)}"
    return None


def reject(candidate, why, error=False):
    candidate.update(status="discarded", note=why, eval_error=error)


def open_candidates(batch):
    return [candidate for candidate in batch["candidates"] if candidate["status"] == "open"]


def refuse_changed_targets(config):
    changed = [path for path in config["targets"]
               if not os.path.isfile(path) or not same_content(path, os.path.join(KEPT_DIR, path))]
    if changed:
        fail_with("ar_loop", f"{', '.join(changed)} differs from the last kept version. Something edited the target "
                             "outside the loop, or a run was killed. To drop that edit, run ar_loop restore.")


def remaining_candidates(log):
    return log["config"]["max_iterations"] - len(experiments_of(log))


def run_batch_command(_):
    log = read_log()
    if log["status"] != "running":
        fail_with("ar_loop run", f"the loop is {log['status']}. Run ar_loop init to start a new one.")
    if os.path.exists(BATCH_FILE):
        fail_with("ar_loop run", "a batch is still open. Run ar_loop continue.")
    refuse_changed_targets(log["config"])
    proposals = read_stdin("ar_loop run")
    allowed = min(log["config"]["batch_size"], remaining_candidates(log))
    if not isinstance(proposals, list) or not 1 <= len(proposals) <= allowed:
        fail_with("ar_loop run", f"stdin must be a JSON list of 1 to {allowed} candidates")
    if not all(isinstance(proposal, dict) and proposal.get("hypothesis") for proposal in proposals):
        fail_with("ar_loop run", "each candidate needs a hypothesis")
    shutil.rmtree(CANDIDATES_DIR, ignore_errors=True)
    first_id = len(log["iterations"]) + 1
    batch = {"number": log.get("batches", 0) + 1, "phase": "eval", "candidates": []}
    for offset, proposal in enumerate(proposals):
        number = first_id + offset
        candidate = {"id": number, "hypothesis": proposal["hypothesis"], "status": "open", "note": "",
                     "reasoning": proposal.get("reasoning", ""), "scores": None, "screen": None,
                     "diff_summary": proposal.get("diff_summary", ""), "eval_error": False}
        problem = build_candidate(number, proposal, log["config"])
        if problem:
            reject(candidate, f"not evaluated: {problem}")
        batch["candidates"].append(candidate)
    if log["config"]["eval_method"] == "judge":
        batch["phase"] = "judge"
    write_json(BATCH_FILE, batch)
    advance(log, batch)


def continue_command(_):
    log = read_log()
    if not os.path.exists(BATCH_FILE):
        fail_with("ar_loop continue", "no batch is open. Propose candidates with ar_loop run.")
    refuse_changed_targets(log["config"])
    advance(log, read_json(BATCH_FILE))


# --- shell evals ------------------------------------------------------------

def next_eval(log, batch):
    """The next (candidate or None for the kept version, key, command), or None."""
    config = log["config"]
    candidates = open_candidates(batch)
    if batch["phase"] == "confirm":
        winner = next(candidate for candidate in candidates if candidate["id"] == batch["winner"])
        if batch.get("kept_rerun") is None:
            return None, "kept_rerun", config["eval_command"]
        return (winner, "rerun", config["eval_command"]) if winner.get("rerun") is None else None
    if config["screen_command"] and len(candidates) > 1:
        unscreened = [candidate for candidate in candidates if candidate["screen"] is None]
        if unscreened:
            return unscreened[0], "screen", config["screen_command"]
        keep_best_screened(config["metrics"][0], candidates)
        candidates = open_candidates(batch)
    unscored = [candidate for candidate in candidates if candidate["scores"] is None]
    return (unscored[0], "scores", config["eval_command"]) if unscored else None


def keep_best_screened(primary, candidates):
    best = best_of(primary, candidates, "screen")
    for candidate in candidates:
        if candidate is not best:
            reject(candidate, f"screened out: {candidate['screen'][primary['name']]} on the screen, "
                              f"candidate {best['id']} had {best['screen'][primary['name']]}")


def best_of(primary, candidates, key):
    return max(candidates, key=lambda candidate: gain(primary, candidate[key][primary["name"]], 0))


def evaluate_version(log, candidate, command):
    """Runs the eval with the candidate in place. The kept version always comes back."""
    targets = log["config"]["targets"]
    try:
        if candidate is not None:
            for path in targets:
                copy_into(candidate_path(candidate["id"], path), path)
        return evaluate(log, command)
    finally:
        restore_kept(targets)


def run_evals(log, batch):
    """Runs evals until the phase is done. False means the call time ran out."""
    started = time.monotonic()
    ran_one = False
    while True:
        following = next_eval(log, batch)
        if following is None:
            return True
        if ran_one and time.monotonic() - started + log.get("longest_eval_seconds", 0) > CALL_SECONDS:
            return False
        candidate, key, command = following
        scores, error = evaluate_version(log, candidate, command)
        ran_one = True
        stop_if_eval_changed(log)
        if error and candidate is None:
            stop_loop(log, "paused", f"the kept version no longer evaluates: {error}")
        if error:
            reject(candidate, f"eval error: {error}", error=True)
            if key == "rerun":
                return True
        elif candidate is None:
            batch[key] = scores
        else:
            candidate[key] = scores
        write_json(BATCH_FILE, batch)
        write_json(LOG_FILE, log)


def pick_shell_winner(log, batch):
    """Leaves at most one open candidate, the best one that beats min_delta."""
    config, primary = log["config"], log["config"]["metrics"][0]
    name = primary["name"]
    best_score = log["best"][name]
    candidates = open_candidates(batch)
    winners = [candidate for candidate in candidates
               if gain(primary, candidate["scores"][name], best_score) > config["min_delta"]]
    winner = best_of(primary, winners, "scores") if winners else None
    for candidate in candidates:
        if candidate in winners and candidate is not winner:
            reject(candidate, f"it also beat the kept version. Try it again on top of candidate {winner['id']}.")
        elif candidate is not winner:
            reject(candidate, f"no gain above {plain_number(config['min_delta'])}")
    return winner


def shell_win_is_confirmed(log, batch, winner):
    primary = log["config"]["metrics"][0]
    name = primary["name"]
    second_gain = gain(primary, winner["rerun"][name], batch["kept_rerun"][name])
    if second_gain > log["config"]["min_delta"]:
        return True
    reject(winner, f"the gain did not repeat: {winner['scores'][name]} at first, then {winner['rerun'][name]} "
                   f"against {batch['kept_rerun'][name]} for the kept version")
    return False


# --- judges -----------------------------------------------------------------

def stage_judges(config, candidate, pair):
    """Two blind copies with swapped order: the first judge sees the edit as A, the second as B."""
    judges = []
    for seat, edited_label in ((1, "A"), (2, "B")):
        judge_id = f"{candidate['id']}-{pair}-{seat}"
        kept_label = "B" if edited_label == "A" else "A"
        folder = os.path.join(JUDGE_DIR, judge_id)
        for path in config["targets"]:
            copy_into(candidate_path(candidate["id"], path), os.path.join(folder, edited_label, path))
            copy_into(os.path.join(KEPT_DIR, path), os.path.join(folder, kept_label, path))
        judges.append({"judge": judge_id, "A": [os.path.join(folder, "A", path) for path in config["targets"]],
                       "B": [os.path.join(folder, "B", path) for path in config["targets"]]})
    return judges


def ask_judges(log, batch, candidates, pair):
    batch["pair"] = pair
    batch["judges"] = [judge for candidate in candidates for judge in stage_judges(log["config"], candidate, pair)]
    write_json(BATCH_FILE, batch)
    write_json(LOG_FILE, log)
    print_result(log, "judge", batch=batch)
    sys.exit(0)


def read_votes(batch, arguments):
    verdicts = {}
    for argument in arguments:
        judge_id, _, verdict = argument.partition(":")
        if verdict not in VERDICTS:
            fail_with("ar_loop judged", f"{argument}: the verdict must be one of {', '.join(VERDICTS)}")
        verdicts[judge_id] = verdict
    expected = {judge["judge"] for judge in batch.get("judges", [])}
    if set(verdicts) != expected:
        fail_with("ar_loop judged", f"give one verdict for each of: {' '.join(sorted(expected)) or 'no judge is waiting'}")
    votes = {}
    for judge_id, verdict in verdicts.items():
        candidate_id, _, seat = judge_id.split("-")
        edited_label = "A" if seat == "1" else "B"
        vote = verdict if verdict in ("tie", "error") else ("edit" if verdict == edited_label else "kept")
        votes.setdefault(int(candidate_id), []).append(vote)
    return votes


def judged_command(arguments):
    log = read_log()
    if not os.path.exists(BATCH_FILE):
        fail_with("ar_loop judged", "no batch is open")
    batch = read_json(BATCH_FILE)
    votes = read_votes(batch, arguments)
    stop_if_eval_changed(log)
    for candidate in open_candidates(batch):
        candidate.setdefault("votes", []).append(votes[candidate["id"]])
        if "error" in votes[candidate["id"]]:
            reject(candidate, "eval error: a judge gave no verdict", error=True)
    batch["judges"] = []
    if batch["phase"] == "judge":
        winner = pick_judged_winner(batch)
        if winner:
            batch.update(phase="judge-confirm", winner=winner["id"])
            ask_judges(log, batch, [winner], 2)
    else:
        winner = next(iter(open_candidates(batch)), None)
        if winner and not judges_confirm(batch["phase"], winner["votes"][-1]):
            reject(winner, f"the second look did not hold: votes {', '.join(winner['votes'][-1])}")
            winner = None
    finish_batch(log, batch, winner)


def pick_judged_winner(batch):
    candidates = open_candidates(batch)
    winners = [candidate for candidate in candidates if candidate["votes"][-1] == ["edit", "edit"]]
    for candidate in candidates:
        if candidate in winners[1:]:
            reject(candidate, f"it also won its comparison. Try it again on top of candidate {winners[0]['id']}.")
        elif candidate not in winners:
            reject(candidate, f"not preferred in both orders: votes {', '.join(candidate['votes'][-1])}")
    return winners[0] if winners else None


def judges_confirm(phase, votes):
    if phase == "judge-veto":
        return votes != ["kept", "kept"]
    return "kept" not in votes and "edit" in votes


# --- the batch as a whole ---------------------------------------------------

def advance(log, batch):
    if batch["phase"].startswith("judge"):
        waiting = open_candidates(batch)
        if not waiting:
            finish_batch(log, batch, None)
        ask_judges(log, batch, waiting, batch.get("pair", 1))
    if not run_evals(log, batch):
        print_result(log, "continue", batch=batch)
        sys.exit(0)
    if batch["phase"] == "eval":
        winner = pick_shell_winner(log, batch)
        if winner is None:
            finish_batch(log, batch, None)
        batch.update(phase="confirm", winner=winner["id"], kept_rerun=None)
        write_json(BATCH_FILE, batch)
        advance(log, batch)
    winner = next(iter(open_candidates(batch)), None)
    if winner and not shell_win_is_confirmed(log, batch, winner):
        winner = None
    if winner and log["config"]["eval_method"] == "composite":
        batch["phase"] = "judge-veto"
        ask_judges(log, batch, [winner], 1)
    finish_batch(log, batch, winner)


def logged_scores(log, candidate):
    """Scores and delta of a candidate for the log. A winner logs its rerun, which selection did not pick."""
    if log["config"]["eval_method"] == "judge":
        votes = [vote for pair in candidate.get("votes", []) for vote in pair]
        better, worse = votes.count("edit"), votes.count("kept")
        return ({"better_votes": better}, {"better_votes": better - worse}) if votes else ({}, {})
    scores = candidate.get("rerun") or candidate["scores"] or {}
    return scores, {name: plain_number(round(score - log["best"][name], 6)) for name, score in scores.items()}


def finish_batch(log, batch, winner):
    log["batches"] = batch["number"]
    for candidate in batch["candidates"]:
        kept = candidate is winner
        scores, delta = logged_scores(log, candidate)
        note = "kept: the gain repeated" if kept else candidate["note"]
        log["iterations"].append({
            "id": candidate["id"], "type": "experiment", "batch": batch["number"], "timestamp": now(),
            "hypothesis": candidate["hypothesis"], "reasoning": f"{note}. {candidate['reasoning']}".strip(),
            "scores": scores, "delta": delta, "status": "kept" if kept else "discarded",
            "eval_error": candidate["eval_error"], "diff_summary": candidate["diff_summary"]})
        candidate["status"] = "kept" if kept else "discarded"
        candidate["note"] = note
    if winner:
        for path in log["config"]["targets"]:
            copy_into(candidate_path(winner["id"], path), path)
        save_kept(log["config"]["targets"])
        log["best"] = logged_scores(log, winner)[0]
    write_json(LOG_FILE, log)
    os.remove(BATCH_FILE)
    status, reason = stop_decision(log, batch)
    if reason:
        stop_loop(log, status, reason, batch)
    update_dashboard()
    print_result(log, "propose", batch=batch)
    sys.exit(0)


def discards_since_last_keep(log):
    count = 0
    batches_with_keep = {entry["batch"] for entry in experiments_of(log) if entry["status"] == "kept"}
    for entry in reversed(experiments_of(log)):
        if entry["batch"] in batches_with_keep:
            break
        count += 1
    return count


def stop_decision(log, batch):
    config = log["config"]
    last_two = experiments_of(log)[-2:]
    if len(last_two) == 2 and all(entry["eval_error"] for entry in last_two) \
            and all(candidate["eval_error"] for candidate in batch["candidates"]):
        return "paused", "the eval failed for every candidate, twice or more in a row"
    reason = no_headroom_reason(config, log["best"])
    if reason:
        return "complete", reason
    if remaining_candidates(log) < 1:
        return "complete", f"max_iterations ({config['max_iterations']}) reached"
    if discards_since_last_keep(log) >= config["consecutive_non_improvements_limit"]:
        return "complete", f"{discards_since_last_keep(log)} candidates in a row without a keep"
    return None, None


def stop_loop(log, status, reason, batch=None):
    log["status"], log["stop_reason"] = status, reason
    write_json(LOG_FILE, log)
    update_dashboard()
    print_result(log, "stop", reason, batch)
    sys.exit(0 if status == "complete" else 1)


def stop_if_eval_changed(log):
    changed = changed_files(FINGERPRINT_FILE)
    if changed:
        restore_kept(log["config"]["targets"])
        stop_loop(log, "error", f"the eval changed during the loop: {'; '.join(changed)}")


# --- output and small commands ----------------------------------------------

def print_result(log, following, reason=None, batch=None):
    kept = [entry for entry in experiments_of(log) if entry["status"] == "kept"]
    result = {"next": following}
    if reason:
        result["stop_reason"] = reason
    if following == "judge":
        result["judges"] = batch["judges"]
    elif batch:
        result["results"] = [{"id": candidate["id"], "status": candidate["status"], "note": candidate["note"],
                              "scores": candidate.get("rerun") or candidate["scores"]}
                             for candidate in batch["candidates"]]
    if following == "propose":
        result["max_candidates"] = min(log["config"]["batch_size"], remaining_candidates(log))
    result.update(status=log["status"], baseline=log["baseline"]["scores"], best=log["best"],
                  candidates=len(experiments_of(log)), kept=len(kept), eval_runs=log.get("eval_runs", 0),
                  longest_eval_seconds=log.get("longest_eval_seconds", 0))
    print(json.dumps(result))


def research_command(_):
    log = read_log()
    note = read_stdin("ar_loop research")
    log["iterations"].append({"id": len(log["iterations"]) + 1, "type": "research", "timestamp": now(),
                              "query": note.get("query", ""), "urls": note.get("urls", []),
                              "learned": note.get("learned", "")})
    write_json(LOG_FILE, log)
    update_dashboard()
    print_result(log, "propose")


def stop_command(arguments):
    if len(arguments) != 2 or arguments[0] not in STOP_STATUSES:
        fail_with("ar_loop stop", f"usage: ar_loop stop <{'|'.join(STOP_STATUSES)}> <reason>")
    log = read_log()
    log["status"], log["stop_reason"] = arguments
    write_json(LOG_FILE, log)
    update_dashboard()
    print_result(log, "stop", arguments[1])


def restore_command(_):
    log = read_log()
    restore_kept(log["config"]["targets"])
    print_result(log, "continue" if os.path.exists(BATCH_FILE) else "propose")


def status_command(_):
    log = read_log()
    history = [{key: entry.get(key) for key in ("id", "status", "hypothesis", "reasoning", "query", "learned")
                if entry.get(key)} for entry in log["iterations"]]
    following = "stop" if log["status"] != "running" else "continue" if os.path.exists(BATCH_FILE) else "propose"
    print(json.dumps({"next": following, "status": log["status"], "goal": log["goal"], "best": log["best"],
                      "targets": log["config"]["targets"], "history": history}, indent=2))


def stop_on_signal(signal_number, _):
    raise KeyboardInterrupt(f"signal {signal_number}")


COMMANDS = {"init": init_command, "run": run_batch_command, "continue": continue_command,
            "judged": judged_command, "research": research_command, "stop": stop_command,
            "restore": restore_command, "status": status_command}


def main():
    if len(sys.argv) < 2 or sys.argv[1] not in COMMANDS:
        fail_with("ar_loop", f"usage: ar_loop <{'|'.join(COMMANDS)}>")
    # SIGTERM and SIGHUP take the path of Ctrl-C, so evaluate_version restores the targets.
    signal.signal(signal.SIGTERM, stop_on_signal)
    signal.signal(signal.SIGHUP, stop_on_signal)
    try:
        COMMANDS[sys.argv[1]](sys.argv[2:])
    except KeyboardInterrupt as interruption:
        print(f"ar_loop: stopped ({interruption or 'interrupt'}). The kept version is back in place. "
              "Run ar_loop continue to go on.", file=sys.stderr)
        sys.exit(130)


if __name__ == "__main__":
    main()
