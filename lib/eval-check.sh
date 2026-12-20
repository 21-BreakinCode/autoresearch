#!/usr/bin/env bash
# Checks of the eval itself, before and during the loop.
#
#   ar_eval_answers      known answers: is a known-bad version scored as bad?
#   ar_eval_noise        run-to-run spread of a metric, for min_delta
#   ar_eval_fingerprint  record the eval files at the start of a loop
#   ar_eval_guard        stop the loop when an eval file changed
#
# Arguments and eval output reach Python through argv and pipes, never inside
# a Python string literal, so quotes in them cannot break the parser.

source "$(dirname "${BASH_SOURCE[0]:-$0}")/common.sh"

AR_EVAL_FINGERPRINT_FILE="${AR_AUTORESEARCH_DIR}/eval-fingerprint.txt"

# ar_eval_answers <answers dir> <eval command> [metric] [direction]
# Each sub-folder of <answers dir> is one known answer. It mirrors the project
# paths of the files it replaces, and its expect file holds pass, fail,
# better, or worse. better and worse compare <metric> with a baseline run on
# the current files. direction is higher_is_better (default) or
# lower_is_better. Every replaced file is restored, also on an error, Ctrl-C,
# SIGTERM, or SIGHUP.
# Prints one JSON object. Exit: 0 every answer right, 1 a wrong answer,
# 2 bad input, 130 stopped by a signal (files restored).
ar_eval_answers() {
  _ar_eval_check_py answers "$@"
}

# ar_eval_noise <eval command> <metric> [runs]
# Runs the eval on the unchanged target <runs> times (default 3) and prints
# the values and their spread (largest minus smallest).
# Exit: 0 done, 2 a run printed no score.
ar_eval_noise() {
  _ar_eval_check_py noise "$@"
}

# ar_eval_fingerprint <file>...
# Writes the SHA-256 of each eval file to .autoresearch/eval-fingerprint.txt.
# Exit: 0 written, 2 no file given or a file is missing.
ar_eval_fingerprint() {
  ar_ensure_dir
  _ar_eval_check_py fingerprint "${AR_EVAL_FINGERPRINT_FILE}" "$@"
}

# ar_eval_guard
# Compares each eval file with .autoresearch/eval-fingerprint.txt and prints
# one "changed: <path>" line for each file that changed or is gone.
# Exit: 0 unchanged, 1 a file changed, 2 no fingerprint.
ar_eval_guard() {
  _ar_eval_check_py guard "${AR_EVAL_FINGERPRINT_FILE}"
}

_ar_eval_check_py() {
  python3 - "$@" <<'PYEOF'
import hashlib, json, os, re, shutil, signal, subprocess, sys, tempfile


def fail_with(name, message):
    print(f"{name}: {message}", file=sys.stderr)
    sys.exit(2)


def run_eval(command):
    completed = subprocess.run(["bash", "-c", command], capture_output=True, text=True)
    return completed.stdout + completed.stderr


def json_lines(output):
    for line in output.splitlines():
        line = line.strip()
        if line.startswith("{") and line.endswith("}"):
            try:
                yield json.loads(line)
            except ValueError:
                continue


def read_metric(output, metric):
    for record in json_lines(output):
        value = record.get(metric)
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            return float(value)
    number = r"([-+]?\d+(?:\.\d+)?)"
    for pattern in (rf"{re.escape(metric)}\s*[:=]\s*{number}", rf"{re.escape(metric)}\s+{number}"):
        match = re.search(pattern, output, re.IGNORECASE)
        if match:
            return float(match.group(1))
    return None


def read_pass(output):
    verdict = None
    for record in json_lines(output):
        if isinstance(record.get("pass"), bool):
            verdict = record["pass"]
    return verdict


def plain_number(value):
    if value is None:
        return None
    return int(value) if float(value).is_integer() else value


EXPECTS = ("pass", "fail", "better", "worse")
RIGHT_WHEN = {
    "pass": ("pass",),
    "fail": ("fail", "no-score"),
    "better": ("better",),
    "worse": ("worse", "no-score"),
}


def answer_files(answer_dir, project_root):
    files = []
    for folder, subfolders, names in os.walk(answer_dir):
        for name in sorted(subfolders + names):
            path = os.path.join(folder, name)
            if os.path.islink(path):
                fail_with("ar_eval_answers", f"{answer_dir}: {os.path.relpath(path, answer_dir)} is a link "
                          f"to {os.readlink(path)}. Put the file itself in the answer.")
        for name in sorted(names):
            relative = os.path.relpath(os.path.join(folder, name), answer_dir)
            if relative == "expect":
                continue
            target = os.path.realpath(os.path.join(project_root, relative))
            if os.path.commonpath([project_root, target]) != project_root:
                fail_with("ar_eval_answers", f"{answer_dir}: {relative} lands outside the project at {target}")
            files.append(relative)
    return files


def read_answers(answers_dir, project_root):
    answers = []
    for name in sorted(os.listdir(answers_dir)):
        answer_dir = os.path.join(answers_dir, name)
        if not os.path.isdir(answer_dir):
            continue
        expect_file = os.path.join(answer_dir, "expect")
        if not os.path.isfile(expect_file):
            fail_with("ar_eval_answers", f"{answer_dir} has no expect file")
        expect = open(expect_file).read().strip()
        if expect not in EXPECTS:
            fail_with("ar_eval_answers", f"{expect_file} holds '{expect}', not one of {', '.join(EXPECTS)}")
        answers.append({"name": name, "dir": answer_dir, "expect": expect,
                        "files": answer_files(answer_dir, project_root)})
    return answers


def make_missing_folders(folder, project_root):
    missing = []
    while folder != project_root and not os.path.isdir(folder):
        missing.append(folder)
        folder = os.path.dirname(folder)
    for path in reversed(missing):
        os.mkdir(path)
    return missing


def run_with_answer(answer, command, project_root):
    backup_dir = tempfile.mkdtemp(prefix="ar-answer-")
    replaced = []
    created_folders = []
    try:
        for relative in answer["files"]:
            target = os.path.join(project_root, relative)
            existed = os.path.isfile(target)
            if existed:
                os.makedirs(os.path.dirname(os.path.join(backup_dir, relative)), exist_ok=True)
                shutil.copy2(target, os.path.join(backup_dir, relative))
            replaced.append((relative, existed))
            created_folders.extend(make_missing_folders(os.path.dirname(target), project_root))
            shutil.copyfile(os.path.join(answer["dir"], relative), target)
        return run_eval(command)
    finally:
        for relative, existed in replaced:
            target = os.path.join(project_root, relative)
            if existed:
                shutil.copy2(os.path.join(backup_dir, relative), target)
            elif os.path.exists(target):
                os.remove(target)
        for folder in sorted(set(created_folders), key=len, reverse=True):
            if os.path.isdir(folder) and not os.listdir(folder):
                os.rmdir(folder)
        shutil.rmtree(backup_dir, ignore_errors=True)


def stop_on_signal(signal_number, frame):
    raise KeyboardInterrupt(f"signal {signal_number}")


def grade(output, expect, metric, baseline, direction):
    if expect in ("pass", "fail"):
        verdict = read_pass(output)
        if verdict is None:
            return "no-score", None
        return ("pass" if verdict else "fail"), None
    score = read_metric(output, metric)
    if score is None:
        return "no-score", None
    gain = score - baseline if direction == "higher_is_better" else baseline - score
    if gain > 0:
        return "better", score
    return ("worse" if gain < 0 else "same"), score


def answers_command(args):
    name = "ar_eval_answers"
    if len(args) < 2:
        fail_with(name, "usage: ar_eval_answers <answers dir> <eval command> [metric] [direction]")
    answers_dir, command = args[0], args[1]
    metric = args[2] if len(args) > 2 else ""
    direction = args[3] if len(args) > 3 else "higher_is_better"
    if direction not in ("higher_is_better", "lower_is_better"):
        fail_with(name, f"direction must be higher_is_better or lower_is_better, not {direction}")
    if not os.path.isdir(answers_dir):
        fail_with(name, f"no answers folder at {answers_dir}")

    project_root = os.path.realpath(os.getcwd())
    answers = read_answers(answers_dir, project_root)
    if not answers:
        fail_with(name, f"no known answers in {answers_dir}")

    needs_baseline = any(answer["expect"] in ("better", "worse") for answer in answers)
    if needs_baseline and not metric:
        fail_with(name, "expect better or worse needs a metric name")
    baseline = read_metric(run_eval(command), metric) if needs_baseline else None
    if needs_baseline and baseline is None:
        fail_with(name, f"the eval printed no {metric} for the current files")

    # A stop by SIGTERM or SIGHUP takes the same path as Ctrl-C, so the
    # finally block of run_with_answer restores the replaced files.
    signal.signal(signal.SIGTERM, stop_on_signal)
    signal.signal(signal.SIGHUP, stop_on_signal)
    results = []
    try:
        for answer in answers:
            output = run_with_answer(answer, command, project_root)
            actual, score = grade(output, answer["expect"], metric, baseline, direction)
            results.append({"name": answer["name"], "expect": answer["expect"], "actual": actual,
                            "score": plain_number(score), "right": actual in RIGHT_WHEN[answer["expect"]]})
    except KeyboardInterrupt as interruption:
        print(f"{name}: stopped ({interruption or 'interrupt'}). Every replaced file is restored.", file=sys.stderr)
        sys.exit(130)

    right_count = sum(1 for result in results if result["right"])
    print(json.dumps({"baseline": plain_number(baseline), "right": right_count,
                      "total": len(results), "answers": results}, indent=2))
    sys.exit(0 if right_count == len(results) else 1)


def noise_command(args):
    name = "ar_eval_noise"
    if len(args) < 2:
        fail_with(name, "usage: ar_eval_noise <eval command> <metric> [runs]")
    command, metric = args[0], args[1]
    runs = int(args[2]) if len(args) > 2 else 3
    values = []
    for run_number in range(1, runs + 1):
        value = read_metric(run_eval(command), metric)
        if value is None:
            fail_with(name, f"run {run_number} printed no {metric}")
        values.append(value)
    print(json.dumps({"metric": metric, "values": [plain_number(value) for value in values],
                      "spread": plain_number(round(max(values) - min(values), 6))}))


def file_sha256(path):
    with open(path, "rb") as handle:
        return hashlib.sha256(handle.read()).hexdigest()


def fingerprint_command(args):
    name = "ar_eval_fingerprint"
    fingerprint_file, eval_files = args[0], args[1:]
    if not eval_files:
        fail_with(name, "name at least one eval file")
    lines = []
    for path in eval_files:
        if not os.path.isfile(path):
            fail_with(name, f"{path} is not a file")
        lines.append(f"{file_sha256(path)}  {path}")
    with open(fingerprint_file, "w") as handle:
        handle.write("\n".join(lines) + "\n")


def guard_command(args):
    fingerprint_file = args[0]
    if not os.path.isfile(fingerprint_file):
        fail_with("ar_eval_guard", f"no fingerprint at {fingerprint_file}. Run ar_eval_fingerprint first.")
    changed = []
    for line in open(fingerprint_file).read().splitlines():
        if not line.strip():
            continue
        recorded_hash, path = line.split("  ", 1)
        if not os.path.isfile(path):
            changed.append(f"changed: {path} (missing)")
        elif file_sha256(path) != recorded_hash:
            changed.append(f"changed: {path}")
    for entry in changed:
        print(entry)
    sys.exit(1 if changed else 0)


COMMANDS = {"answers": answers_command, "noise": noise_command,
            "fingerprint": fingerprint_command, "guard": guard_command}
COMMANDS[sys.argv[1]](sys.argv[2:])
PYEOF
}
