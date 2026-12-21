"""Measures how well Claude understands each output format.

  run.py prepare                      remake every format from the recordings
  run.py count                        size and input tokens of each format
  run.py run --runner api|cc [--recordings 091644 ...] [--conditions TI ...] [--runs 3]
  run.py report

Answers and grades go to out/results/ and are skipped when they already exist.
"""
import argparse, base64, concurrent.futures as cf, datetime, json, os, pathlib, shutil, subprocess, tempfile, threading, time, zipfile
from collections import defaultdict
import anthropic, yaml
from PIL import Image

HERE = pathlib.Path(__file__).parent
RECORDINGS, FORMATS, RESULTS = HERE / "recordings", HERE / "out" / "formats", HERE / "out" / "results"
MODEL = "claude-opus-5-5"
PRICE = dict(input=4.0, write=5.0, read=0.2, output=20.0)  # dollars per million tokens
API = ["T", "T-M", "TI", "TI-M", "TP", "TP-M", "FPS1"]
CODE = ["T", "T-M", "TI", "TI-M", "TP", "TP-M", "FPS1", "Z", "V"]
# Smaller formats. C<n> is the compact one with at most n moments, S<n> is TI-M scaled down to n pixels.
SMALL = ["S1024", "S768", "C6", "C12", "C20", "C20-S", "C12-640", "C20-1024", "CA", "CA-640", "CB", "CB-PDF", "CB-V", "CB2", "CB-768", "CC", "CC-320"]
# What the app pastes into a terminal.
HELP = ["D"]
ALL = list(dict.fromkeys(API + SMALL + CODE + HELP))
# Set CLAUDE to use another build of Claude Code than the one on PATH.
CLAUDE = os.environ.get("CLAUDE", "claude")
# "cc" grades with Claude Code's login, "api" with API credits.
GRADER = os.environ.get("GRADER", "api")
MAX_REQUEST = 32_000_000  # bytes, after base64
client = anthropic.Anthropic(max_retries=6)
print_lock = threading.Lock()

INTRO = ("This is a screen recording I made to show you something, in the form it was handed to you. "
         "Go through all of it before you answer.")
ASK = ("Answer these questions about the recording. Be specific and brief (one to three sentences each). "
       "If the material doesn't show the answer, say so instead of guessing.\n\n{questions}")
TASK = ("Write a change request for a coding agent, based on this recording: each issue with where it is on screen, "
        "steps to reproduce, and the expected behavior. If I don't ask for any change, say that instead.")


def obj(**props):
    return {"type": "object", "properties": props, "required": list(props), "additionalProperties": False}


TEXT = {"type": "string"}
ANSWERS = obj(answers={"type": "array", "items": obj(id=TEXT, answer=TEXT)})
GRADES = obj(grades={"type": "array", "items": obj(id=TEXT, reason=TEXT, score={"type": "number", "enum": [0, 0.5, 1]})})


def say(*a):
    with print_lock:
        print(*a, flush=True)


def stems(only=None):
    found = sorted(p.name for p in RECORDINGS.iterdir() if (p / "questions.yaml").exists())
    return [s for s in found if not only or any(s.endswith(o) for o in only)]


def load(stem, name):
    return yaml.safe_load((RECORDINGS / stem / name).read_text())


def files(stem, cond):
    """Transcript first, then the rest in order."""
    if cond in HELP:
        return sorted(p for p in (FORMATS / stem / "D").iterdir() if p.name != "pasted.txt")
    if cond == "CB-V":  # what the app pastes into a terminal
        return files(stem, "CB") + [RECORDINGS / stem / f"{stem}.mp4"]
    folder = FORMATS / stem / cond
    return sorted(folder.iterdir(), key=lambda p: (p.suffix != ".md", p.name))


def prepare():
    subprocess.run([HERE / "build-generator.sh"], check=True, capture_output=True)
    folders = [RECORDINGS / s for s in stems()]
    for mode in ("make", "extras", "compact"):
        subprocess.run([HERE.parent / "build/generate", mode, FORMATS, *folders], check=True)
    for s in stems():
        z = FORMATS / s / "Z"
        shutil.rmtree(z, ignore_errors=True)
        z.mkdir()
        with zipfile.ZipFile(z / f"{s}.zip", "w", zipfile.ZIP_DEFLATED) as out:
            for f in files(s, "TI-M"):
                out.write(f, f.name)
        for edge in (1024, 768):
            small = FORMATS / s / f"S{edge}"
            shutil.rmtree(small, ignore_errors=True)
            small.mkdir()
            for f in files(s, "TI-M"):
                if f.suffix == ".jpg":
                    image = Image.open(f)
                    image.thumbnail((edge, edge), Image.LANCZOS)
                    image.save(small / f.name, quality=80)
                else:
                    shutil.copy(f, small)


# --- Messages API

def content(stem, cond):
    blocks = [{"type": "text", "text": INTRO}]
    for f in files(stem, cond):
        data = f.read_bytes()
        if f.suffix == ".md":
            blocks.append({"type": "text", "text": f'<file name="{f.name}">\n{data.decode()}\n</file>'})
        else:
            blocks.append({"type": "text", "text": f.name})
            kind, media = ("document", "application/pdf") if f.suffix == ".pdf" else ("image", {".png": "image/png", ".webp": "image/webp"}.get(f.suffix, "image/jpeg"))
            blocks.append({"type": kind, "source": {"type": "base64", "media_type": media, "data": base64.b64encode(data).decode()}})
    return blocks


def too_big(stem, cond):
    return sum(f.stat().st_size for f in files(stem, cond)) * 4 / 3 > MAX_REQUEST


def call(blocks, schema=None):
    """One request. Returns the text and what it took."""
    config = {"effort": "high"}
    if schema:
        config["format"] = {"type": "json_schema", "schema": schema}
    start = time.time()
    with client.messages.stream(model=MODEL, max_tokens=32000, thinking={"type": "adaptive"}, output_config=config,
                                messages=[{"role": "user", "content": blocks}]) as stream:
        message = stream.get_final_message()
    if message.stop_reason != "end_turn":
        raise RuntimeError(f"stopped early: {message.stop_reason}")
    u = message.usage
    write, read = u.cache_creation_input_tokens or 0, u.cache_read_input_tokens or 0
    return "".join(b.text for b in message.content if b.type == "text"), {
        "seconds": time.time() - start,
        "input": u.input_tokens + write + read, "output": u.output_tokens,
        "billed": (u.input_tokens * PRICE["input"] + write * PRICE["write"] + read * PRICE["read"] + u.output_tokens * PRICE["output"]) / 1e6,
    }


def ask_api(stem, cond, prompt, schema):
    blocks = content(stem, cond)
    # Repeat runs of the same request reuse the recording from the cache.
    blocks[-1]["cache_control"] = {"type": "ephemeral"}
    return call(blocks + [{"type": "text", "text": prompt}], schema)


# --- Claude Code

def lay_out(stem, cond, tmp):
    """Puts the files in `tmp` and returns what the person would have pasted."""
    if cond in HELP:
        for f in files(stem, cond):
            shutil.copy(f, tmp)
        return (FORMATS / stem / "D" / "pasted.txt").read_text().replace("{folder}", str(tmp))  # exactly as pasted
    if cond.startswith("C"):
        # So does the app, for a terminal, but its text is the whole transcript.
        for f in files(stem, cond):
            shutil.copy(f, tmp)
        text = files(stem, cond)[0].read_text().replace("\n- feedback-", f"\nThe files are in {tmp}. Open all the pictures before you act, at once if you can.\n\n- feedback-", 1)
        if cond == "CB-V":
            text = text.replace("\n\n## Timeline", f"\n- {stem}.mp4: the whole recording. The pictures are enough for most things. If you need a moment that they don't show, take frames from this with ffmpeg.\n\n## Timeline", 1)
        return f"{INTRO}\n\n{text}"
    for f in files(stem, cond):
        shutil.copy(f, tmp)
    return f"{INTRO} The files are in the current folder:\n" + "\n".join(f"- {f.name}" for f in files(stem, cond))


def ask_cc(stem, cond, prompt, schema):
    with tempfile.TemporaryDirectory(prefix="recording-") as tmp:
        given = lay_out(stem, cond, tmp)
        command = [CLAUDE, "-p", "--model", MODEL, "--effort", "high", "--output-format", "json",
                   "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence",
                   "--tools", "Read,Bash", "--allowedTools", "Read", "Bash(ls:*)", "Bash(unzip:*)", "Bash(ffmpeg:*)", "Bash(ffprobe:*)"]
        if schema:
            command += ["--json-schema", json.dumps(schema)]
        start = time.time()
        done = subprocess.run(command, input=f"{given}\n\n{prompt}",
                              cwd=tmp, capture_output=True, text=True, timeout=1800)
        try:
            out = json.loads(done.stdout)
        except json.JSONDecodeError:
            raise RuntimeError(f"claude exited {done.returncode}: {(done.stdout + done.stderr)[-300:]}")
        if out.get("is_error") or out.get("subtype") != "success":
            raise RuntimeError(f"claude failed: {str(out.get('result'))[:300]}")
    u = out["usage"]
    text = json.dumps(out["structured_output"]) if schema else out["result"]
    return text, {"seconds": time.time() - start, "turns": out["num_turns"], "output": u["output_tokens"],
                  "input": u["input_tokens"] + u["cache_creation_input_tokens"] + u["cache_read_input_tokens"],
                  "billed": out["total_cost_usd"]}


# --- Codex

CODEX_MODEL = "gpt-6.3-astra"


def ask_codex(stem, cond, prompt, schema):
    with tempfile.TemporaryDirectory(prefix="recording-") as tmp, tempfile.TemporaryDirectory() as aside:
        given = lay_out(stem, cond, tmp)
        command = ["codex", "exec", "--ignore-user-config", "--ignore-rules", "--ephemeral", "--skip-git-repo-check",
                   "-s", "read-only", "-C", tmp, "-m", CODEX_MODEL, "-c", 'model_reasoning_effort="high"', "--json"]
        if cond in HELP:  # room to save frames from the video, in the recording's folder only
            command[command.index("read-only")] = "workspace-write"
        if schema:
            path = pathlib.Path(aside) / "schema.json"
            path.write_text(json.dumps(schema))
            command += ["--output-schema", path]
        start = time.time()
        done = subprocess.run(command + ["-"], input=f"{given}\n\n{prompt}", capture_output=True, text=True, timeout=1800)
    events = [json.loads(line) for line in done.stdout.splitlines() if line.startswith("{")]
    texts = [e["item"]["text"] for e in events if e["type"] == "item.completed" and e["item"]["type"] == "agent_message"]
    used = [e["usage"] for e in events if e["type"] == "turn.completed"]
    if not texts or not used:
        raise RuntimeError(f"codex exited {done.returncode}: {(done.stdout + done.stderr)[-300:]}")
    u = used[-1]
    return texts[-1], {"seconds": time.time() - start, "turns": sum(e["type"] == "item.completed" for e in events), "output": u["output_tokens"],
                       "input": u["input_tokens"], "cached": u["cached_input_tokens"], "billed": 0}


# --- Grading

def grade_cc(prompt):
    """Grades with Claude Code's login instead of API credits."""
    done = subprocess.run([CLAUDE, "-p", "--model", MODEL, "--effort", "high", "--output-format", "json", "--setting-sources", "", "--strict-mcp-config",
                           "--disable-slash-commands", "--no-session-persistence", "--tools", "", "--json-schema", json.dumps(GRADES)],
                          input=prompt, cwd=tempfile.gettempdir(), capture_output=True, text=True, timeout=900)
    try:
        out = json.loads(done.stdout)
        return json.dumps(out["structured_output"]), {"billed": 0}
    except (json.JSONDecodeError, KeyError):
        raise RuntimeError(f"grading failed: {(done.stdout + done.stderr)[-300:]}")


def grade(prompt, ids):
    text, usage = grade_cc(prompt) if GRADER == "cc" else call([{"type": "text", "text": prompt}], GRADES)
    grades = {g["id"]: g for g in json.loads(text)["grades"]}
    if set(grades) != set(ids):
        raise RuntimeError(f"graded {sorted(grades)} instead of {ids}")
    return grades, usage


def grade_answers(questions, answers):
    parts = [f"<item id=\"{q['id']}\">\nQuestion: {q['q']}\nReference: {q['a']}\nAnswer: {answers.get(q['id'], '(none)')}\n</item>" for q in questions]
    return grade("Grade each answer about a screen recording against its reference, which is correct. "
                 "1: says the same on every point that the question asks about. Other wording, extra correct detail and small differences in time are fine. "
                 "0.5: right in part, or too vague to be sure. 0: wrong, missing, or says it can't tell. "
                 "An answer that contradicts the reference on the main point gets 0.\n\n" + "\n".join(parts), [q["id"] for q in questions])


def grade_task(rubric, text):
    items = "\n".join(f"- {r['id']}: {r['item']}" for r in rubric)
    return grade("Below is a change request written from a screen recording, and a checklist of what it should contain. Score each checklist item: "
                 f"1 if the text fully meets it, 0.5 if in part, 0 if not.\n\n<checklist>\n{items}\n</checklist>\n\n<text>\n{text}\n</text>", [r["id"] for r in rubric])


# --- Running

def one(runner, stem, cond, kind, run):
    path = RESULTS / runner / stem / cond / f"{kind}-{run}.json"
    if path.exists():
        return 0
    ask = {"api": ask_api, "cc": ask_cc, "codex": ask_codex}[runner]
    if kind == "qa":
        questions = load(stem, "questions.yaml")
        text, usage = ask(stem, cond, ASK.format(questions="\n".join(f"{q['id']}: {q['q']}" for q in questions)), ANSWERS)
        answer = {a["id"]: a["answer"] for a in json.loads(text)["answers"]}
        if set(answer) != {q["id"] for q in questions}:
            raise RuntimeError(f"answered only {sorted(answer)}")
        grades, grading = grade_answers(questions, answer)
    else:
        answer, usage = ask(stem, cond, TASK, None)
        grades, grading = grade_task(load(stem, "rubric.yaml"), answer)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"answer": answer, "grades": grades, "usage": usage, "grading": grading}, indent=1))
    score = sum(g["score"] for g in grades.values()) / len(grades)
    say(f"{runner} {stem[-6:]} {cond:5} {kind}-{run}: {score:.2f}  {usage['input']:>7} in  {usage['output']:>5} out  "
        f"{usage['seconds']:.0f}s  ${usage['billed']:.3f} + ${grading['billed']:.3f}")
    return usage["billed"] + grading["billed"]


def run(args):
    conds = args.conditions or (API if args.runner == "api" else CODE)
    groups = []
    for stem in stems(args.recordings):
        for cond in conds:
            if args.runner == "api" and too_big(stem, cond):
                say(f"skipped {stem[-6:]} {cond}: over the API's request size limit")
                continue
            groups += [(stem, cond, kind) for kind in ("qa", "task")]

    def group(g):
        # One after another, so that later runs find the first one's cache.
        total = 0
        for n in range(1, args.runs + 1):
            try:
                total += one(args.runner, *g, n)
            except (anthropic.APIError, RuntimeError, subprocess.TimeoutExpired, KeyError, ValueError) as e:
                say(f"FAILED {g[0][-6:]} {g[1]} {g[2]}-{n}: {type(e).__name__} {str(e)[:300]}")
        return total

    with cf.ThreadPoolExecutor(args.workers) as pool:
        say(f"total ${sum(pool.map(group, groups)):.2f}")


def count():
    rows = {}
    for stem in stems():
        for cond in ALL:
            fs = files(stem, cond)
            row = rows[f"{stem[-6:]} {cond}"] = {"bytes": sum(f.stat().st_size for f in fs), "files": len(fs), "tokens": None}
            if cond in API and not too_big(stem, cond):
                row["tokens"] = client.messages.count_tokens(model=MODEL, messages=[{"role": "user", "content": content(stem, cond)}]).input_tokens
            say(f"{stem[-6:]} {cond:5} {row['files']:>4} files {row['bytes'] / 1e6:6.2f} MB {row['tokens'] or '-':>8} tokens")
    RESULTS.mkdir(parents=True, exist_ok=True)
    (RESULTS / "counts.json").write_text(json.dumps(rows, indent=1))


def mean(values):
    values = list(values)
    return sum(values) / len(values) if values else None


def report():
    """Every recording counts the same, however many questions it has."""
    counts = json.loads((RESULTS / "counts.json").read_text()) if (RESULTS / "counts.json").exists() else {}
    out = [f"# Format comparison, {datetime.date.today()}", "",
           f"Model {MODEL}, effort high, {len(stems())} recordings. Scores are averages from 0 to 100; every recording counts the same. "
           "Cost is what one question set or change request costs at list price without caching."]
    misses = []
    for runner in ("api", "cc", "codex"):
        done = defaultdict(list)  # condition -> (recording, kind, run, result)
        for path in sorted((RESULTS / runner).glob("*/*/*.json")):
            stem, cond = path.parts[-3:-1]
            kind, n = path.stem.split("-")
            done[cond].append((stem, kind, n, json.loads(path.read_text())))
        if not done:
            continue
        types = {(s, q["id"]): q["type"] for s in stems() for q in load(s, "questions.yaml")}
        names = sorted(set(types.values()))

        def score(rows, kind, only=lambda s, i: True):
            by = defaultdict(list)
            for stem, k, _, r in rows:
                if k == kind:
                    by[stem] += [g["score"] for i, g in r["grades"].items() if only(stem, i)]
            return mean(mean(v) for v in by.values() if v)

        pct = lambda v: "-" if v is None else f"{v * 100:.0f}"
        out += ["", f"## {dict(api='Messages API', cc='Claude Code', codex=f'Codex, {CODEX_MODEL}')[runner]}"]
        order = [c for c in ALL if c in done]
        have = {c: frozenset(r[0] for r in done[c]) for c in order}
        # A format that can't do every recording is compared again on the ones it can do.
        for every in sorted(set(have.values()), key=len, reverse=True):
            out += ["", f"{len(every)} recordings:", "",
                    "| Format | Questions | Change request | " + " | ".join(names) + " | MB | Files | Input tokens | Cost | Seconds | Runs |",
                    "|" + "---|" * (9 + len(names))]
            for cond in order:
                if not every <= have[cond]:
                    continue
                rows = [r for r in done[cond] if r[0] in every]
                size = [counts[f"{s[-6:]} {cond}"] for s in every if f"{s[-6:]} {cond}" in counts]
                use = [r[3]["usage"] for r in rows]
                cost = mean((u["input"] * PRICE["input"] + u["output"] * PRICE["output"]) / 1e6 if runner == "api" else u["billed"] for u in use)
                cells = [pct(score(rows, "qa")), pct(score(rows, "task"))]
                cells += [pct(score(rows, "qa", lambda s, i, n=n: types[s, i] == n)) for n in names]
                cells += [f"{mean(c['bytes'] for c in size) / 1e6:.1f}" if size else "-", f"{mean(c['files'] for c in size):.0f}" if size else "-",
                          f"{mean(u['input'] for u in use):,.0f}", f"${cost:.3f}", f"{mean(u['seconds'] for u in use):.0f}", str(len(rows))]
                out.append(f"| {cond} | " + " | ".join(cells) + " |")
        for cond in order:
            lost = defaultdict(list)
            for stem, kind, _, r in done[cond]:
                for i, g in r["grades"].items():
                    if g["score"] < 1:
                        lost[stem, i].append(g)
            misses += ["", f"### {cond}, {runner}", ""] + [
                f"- {s[-6:]} {i} ({', '.join(str(g['score']) for g in gs)}): {gs[0]['reason']}" for (s, i), gs in sorted(lost.items())]
    out += ["", "## What each format got wrong"] + misses
    path = HERE / "results" / f"{datetime.date.today()}.md"
    path.parent.mkdir(exist_ok=True)
    path.write_text("\n".join(out) + "\n")
    print(path)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command", choices=["prepare", "count", "run", "report"])
    p.add_argument("--runner", choices=["api", "cc", "codex"], default="api")
    p.add_argument("--recordings", nargs="*")
    p.add_argument("--conditions", nargs="*")
    p.add_argument("--runs", type=int, default=3)
    p.add_argument("--workers", type=int, default=6)
    args = p.parse_args()
    {"prepare": prepare, "count": count, "report": report, "run": lambda: run(args)}[args.command]()
