# Format evals

These measure how well an agent understands a recording in each output format, so you can tell whether a change to the pictures or the transcript helps or hurts.

- `build-generator.sh` builds `build/generate` from the app's own code. It remakes the output of a saved recording in several formats, such as text only, separate pictures, one PDF, with and without motion strips, compact sheets, and what's pasted into a terminal.
- `run.py` gives each format to Claude (Messages API or Claude Code) or Codex, asks questions about the recording and a change request, and grades the answers with Claude.

## Recordings

Recordings aren't in the repo, because they show whoever made them. Make your own:

1. Record something with Fillm, then use **Save…** on the pill or in the menu. That always saves the video, transcript and events.
2. Put the saved folder in `evals/recordings/`. It should hold `<name>.mp4` and `<name>-events.json`, where `<name>` is the folder's name.
3. Add a `questions.yaml` with what an agent should be able to answer from the recording:

   ```yaml
   - id: q1
     type: where          # any label; the report gives a score per label
     q: Which button did I circle?
     a: The blue "Save" button at the top right of the dialog.
   ```

4. Add a `rubric.yaml` with what a good change request from it contains:

   ```yaml
   - id: r1
     item: Says that the Save button moves when the dialog opens.
   ```

A handful of short recordings with different kinds of feedback (a visual bug, an animation, a layout change, a flow across several screens) is enough to see differences between formats.

## Running

```sh
python3 -m venv evals/.venv && evals/.venv/bin/pip install -r evals/requirements.txt
evals/.venv/bin/python evals/run.py prepare             # remake every format
evals/.venv/bin/python evals/run.py count               # size and tokens of each format
evals/.venv/bin/python evals/run.py run --runner api    # or --runner cc (Claude Code) or codex
evals/.venv/bin/python evals/run.py report              # writes evals/results/<date>.md
```

The API runner needs an Anthropic API key (`ANTHROPIC_API_KEY`) and costs money: a full run over five recordings with three runs each is roughly $20 to $40. `--runs 1` and `--conditions` cut that down. Results are saved and skipped on the next run, so you can stop and go on later. `GRADER=cc` grades with your Claude Code login instead of API credits.
