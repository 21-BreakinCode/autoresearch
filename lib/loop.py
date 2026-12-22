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
from loop_config import checked_config, gain, no_headroom_reason

STATE_DIR = ".autoresearch"
LOG_FILE = f"{STATE_DIR}/experiments.json"
BATCH_FILE = f"{STATE_DIR}/batch.json"
KEPT_DIR = f"{STATE_DIR}/snapshot"
CANDIDATES_DIR = f"{STATE_DIR}/candidates"
JUDGE_DIR = f"{STATE_DIR}/judge"
FINGERPRINT_FILE = f"{STATE_DIR}/eval-fingerprint.txt"
PROGRAM_FILE = f"{STATE_DIR}/program.md"
LIB_DIR = os.path.dirname(os.path.abspath(__file__))

STOP_STATUSES = ("paused", "error", "complete")
VERDICTS = ("A", "B", "tie", "error")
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


def put_in_place(source, target):
    """Copies a version into the project with a modification time that only goes up, one second at a time.

    A build cache such as Python bytecode compares the time in seconds and the size, so two versions of
    one size in one second would look the same, and the eval would score the old one.
    """
    previous = os.stat(target).st_mtime if os.path.exists(target) else 0
    copy_into(source, target)
    changed_at = max(time.time(), int(previous) + 1)
    os.utime(target, (changed_at, changed_at))


def save_kept(targets):
    for path in targets:
        copy_into(path, os.path.join(KEPT_DIR, path))


def restore_kept(targets):
    for path in targets:
        put_in_place(os.path.join(KEPT_DIR, path), path)


def same_content(first, second):
    with open(first, "rb") as one, open(second, "rb") as other:
        return one.read() == other.read()


def update_dashboard():
    done = subprocess.run(["bash", "-c", 'source "$1" && ar_dashboard_generate', "_",
                           os.path.join(LIB_DIR, "dashboard.sh")], capture_output=True, text=True)
    if done.returncode != 0:
        print(f"ar_loop: the dashboard was not updated: {done.stderr.strip()}", file=sys.stderr)


# --- evals ---------------------------------------------------------------------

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


def candidate_path(folder, path):
    return os.path.join(CANDIDATES_DIR, folder, path)


def kept_texts(targets):
    texts = {}
    for path in targets:
        with open(os.path.join(KEPT_DIR, path), newline="") as handle:
            texts[path] = handle.read()
    return texts


def apply_edits(texts, edits):
    """The texts with every edit applied, or why one edit does not apply."""
    edited = dict(texts)
    for edit in edits:
        path = edit.get("path")
        if path not in edited:
            return None, f"{path} is not a target file"
        text, problem = edited_text(edited[path], edit)
        if problem:
            return None, f"{path}: {problem}"
        edited[path] = text
    return edited, None


def write_candidate(folder, texts, config):
    """Writes the candidate files. Returns why they cannot be evaluated, or None."""
    for path, text in texts.items():
        copy_into(os.path.join(KEPT_DIR, path), candidate_path(folder, path))
        with open(candidate_path(folder, path), "w", newline="") as handle:
            handle.write(text)
    for path, cap in config["size_caps"].items():
        size = os.path.getsize(candidate_path(folder, path))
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
    kept = kept_texts(log["config"]["targets"])
    batch = {"number": log.get("batches", 0) + 1, "phase": "eval", "candidates": []}
    for offset, proposal in enumerate(proposals):
        number = first_id + offset
        candidate = {"id": number, "hypothesis": proposal["hypothesis"], "status": "open", "note": "",
                     "reasoning": proposal.get("reasoning", ""), "scores": None, "screen": None,
                     "diff_summary": proposal.get("diff_summary", ""), "eval_error": False,
                     "edits": proposal.get("edits") or [], "folder": str(number)}
        texts, problem = apply_edits(kept, candidate["edits"])
        if texts == kept:
            problem = "it changes nothing"
        problem = problem or write_candidate(candidate["folder"], texts, log["config"])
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
    if batch["phase"] == "merge":
        merged = batch["merged"]
        return (merged, "scores", config["eval_command"]) if merged["scores"] is None else None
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
                put_in_place(candidate_path(candidate["folder"], path), path)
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
            if batch["phase"] in ("merge", "confirm"):
                return True
        elif candidate is None:
            batch[key] = scores
        else:
            candidate[key] = scores
        write_json(BATCH_FILE, batch)
        write_json(LOG_FILE, log)


def pick_shell_winner(log, batch):
    """Leaves at most one open candidate, the best one that beats min_delta. The others that beat it become also_won."""
    config, primary = log["config"], log["config"]["metrics"][0]
    name = primary["name"]
    best_score = log["best"][name]
    candidates = open_candidates(batch)
    winners = [candidate for candidate in candidates
               if gain(primary, candidate["scores"][name], best_score) > config["min_delta"]]
    winner = best_of(primary, winners, "scores") if winners else None
    for candidate in candidates:
        if candidate in winners and candidate is not winner:
            reject(candidate, f"it also beat the kept version. Try it again on top of candidate {winner['id']}")
            candidate["also_won"] = True
        elif candidate is not winner:
            reject(candidate, f"no gain above {plain_number(config['min_delta'])}")
    return winner


def merged_winners(log, batch, winner):
    """One version with every winner whose edits still apply on top of the best one, or None.

    Only for a repeatable eval, one with min_delta 0. On a noisy eval, a lucky candidate would ride along
    with a real gain, and no rerun could tell the two apart.
    """
    config, primary = log["config"], log["config"]["metrics"][0]
    others = [candidate for candidate in batch["candidates"] if candidate.get("also_won")]
    if config["min_delta"] > 0 or not others:
        return None
    others.sort(key=lambda candidate: gain(primary, candidate["scores"][primary["name"]], 0), reverse=True)
    texts, _ = apply_edits(kept_texts(config["targets"]), winner["edits"])
    members = []
    for candidate in others:
        combined, problem = apply_edits(texts, candidate["edits"])
        if not problem and combined != texts and not any("content" in edit for edit in candidate["edits"]):
            texts = combined
            members.append(candidate["id"])
    folder = f"{winner['id']}-merged"
    if not members or write_candidate(folder, texts, config):
        return None
    return {"id": winner["id"], "folder": folder, "members": members, "scores": None, "status": "open"}


def use_merged_if_better(log, batch, winner):
    merged, primary = batch["merged"], log["config"]["metrics"][0]
    name = primary["name"]
    if merged["scores"] and gain(primary, merged["scores"][name], winner["scores"][name]) > 0:
        winner.update(folder=merged["folder"], scores=merged["scores"], merged_with=merged["members"])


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
            copy_into(candidate_path(candidate["folder"], path), os.path.join(folder, edited_label, path))
            copy_into(os.path.join(KEPT_DIR, path), os.path.join(folder, kept_label, path))
        judges.append({"judge": judge_id, "task": write_judge_task(folder, config)})
    return judges


def write_judge_task(folder, config):
    """The whole input of a judge, so no prompt can leak which version is new or change the criteria."""
    lines = ["# Judge task", "", "## Criteria", "", config["llm_judge_criteria"], "", "## Files", ""]
    for path in config["targets"]:
        for label in ("A", "B"):
            lines.append(f"- Version {label}: {os.path.abspath(os.path.join(folder, label, path))}")
    task_file = os.path.abspath(os.path.join(folder, "task.md"))
    with open(task_file, "w") as handle:
        handle.write("\n".join(lines) + "\n")
    return task_file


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
            reject(candidate, f"it also won its comparison. Try it again on top of candidate {winners[0]['id']}")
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
        merged = merged_winners(log, batch, winner)
        batch.update(phase="merge" if merged else "confirm", winner=winner["id"], merged=merged, kept_rerun=None)
        write_json(BATCH_FILE, batch)
        advance(log, batch)
    if batch["phase"] == "merge":
        use_merged_if_better(log, batch, open_candidates(batch)[0])
        batch["phase"] = "confirm"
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
    merged_with = winner.get("merged_with", []) if winner else []
    for candidate in batch["candidates"]:
        kept = candidate is winner or candidate["id"] in merged_with
        scores, delta = logged_scores(log, candidate)
        note = candidate["note"]
        if candidate is winner:
            note = "kept: the gain repeated"
            if merged_with:
                note += f", merged with {', '.join(str(member) for member in merged_with)}"
        elif kept:
            note = f"kept: merged into candidate {winner['id']}"
        log["iterations"].append({
            "id": candidate["id"], "type": "experiment", "batch": batch["number"], "timestamp": now(),
            "hypothesis": candidate["hypothesis"], "reasoning": f"{note}. {candidate['reasoning']}".strip(),
            "scores": scores, "delta": delta, "status": "kept" if kept else "discarded",
            "eval_error": candidate["eval_error"], "diff_summary": candidate["diff_summary"]})
        candidate["status"] = "kept" if kept else "discarded"
        candidate["note"] = note
    if winner:
        for path in log["config"]["targets"]:
            put_in_place(candidate_path(winner["folder"], path), path)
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
