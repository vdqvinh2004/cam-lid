# Calibration (spec 037 T001, T002, T010)

Measured on the owner's Mac (Mac17,3, macOS 27.0.1), 2026-12-03. Each run used a short harmless prompt (for example
"write 800 words about clouds") in a temporary folder. Every 5 s, a script recorded:

- the age of the newest modification time under the agent's session folder;
- "own": the age of the newest file under that folder that the agent's process subtree had open (`lsof`), seen at any
  sample;
- the CPU of the subtree, as a fraction of one core.

No session file was opened or read: only `stat` and `lsof` were used.

## Session files (T001)

| Agent, version | Run | What was written, and when |
|---|---|---|
| Claude Code 2.1.334 | this interactive session, many turns with tools | `~/.claude/projects/<cwd with every non-alphanumeric as "-">/<session>.jsonl` was written at each step (message, tool call, tool result). The file is not kept open. |
| Codex 0.173.0 | `codex exec`, one 47 s answer | Its own rollout file (`~/.codex/sessions/YYYY/MM/DD/rollout-….jsonl`, kept open by the codex process for the whole run) was written at the start and the end only. "Own" age reached 26 s mid-answer. CPU was 0.004–0.011 after launch. |
| Codex 0.173.0 | `codex exec`, a turn running `sleep 75` | Nothing was written during the tool call: "own" age reached 48 s, then it reset when the tool result came back (t = 67 s) and again at the end. The shared date folder's age stayed at 0–7 s throughout, because other live Codex sessions (Orca's) write there. |
| OpenCode 2.4.3 | `opencode run`, one 43 s answer | Everything goes into one database (`~/.local/share/opencode/opencode.db`) that every session shares. Its age reached 32 s mid-answer, and it was written at the end. |
| Pi 1.7.0 | `pi -p`, one 55 s answer | `~/.pi/agent/sessions/--<cwd without its leading "/", "/" as "-">--/<session>.jsonl` was created at the start, then not written for 50 s until the end. The file is not kept open. CPU was 0.008–0.045. |
| Gemini CLI, Copilot CLI | — | Not installed. Not measured (owner decision, 2026-12-03). |

**Finding:** these agents write at the boundaries of a turn's steps (message, tool call, tool result), not while one
answer streams. A turn with several steps keeps writing; a single long answer leaves a gap as long as itself.

## Per-agent decision (T002, spec D1)

| Agent | Signal | Why |
|---|---|---|
| Claude Code | on | Written at each step; the folder is per working directory. |
| Codex | on | Its own rollout file is held open, so it can be told apart from other sessions' files in the shared date folder. |
| Pi | on | Written at each step; the folder is per working directory. |
| OpenCode | off | One shared database: a write cannot be tied to one process. |
| Gemini CLI, Copilot CLI | off | Not measured. |

The app counts a write within the last 10 s (two samples) as work. The usual 45 s quiet period then keeps the agent
"working". So any gap between writes of up to about 55 s stays covered. Codex's longest measured gap, 48 s inside a
`sleep 75` tool call, is within that.

Two Claude Code or Pi sessions in the same working directory share one folder, so a write by either counts for both.
[Spec 015's calibration](../015-agent-activity-observer/calibration.md) dropped the signal over this. This time each
agent's folder is narrowed to its own working directory, and Codex to its own open file.

## GPU (T010)

Ollama 0.40.19 (Homebrew) with `llama3.2:1b`. Ollama was installed for this measurement and then removed with the
model, as the owner chose. Ollama runs the model in a `llama-server` child of `ollama serve`, and that child is the GPU
client. The app therefore sums GPU time over the server's whole subtree.

GPU fraction is the growth of `accumulatedGPUTime` per wall second. The source is the `AppUsage` of the
`AGXDeviceUserClient` entries whose `IOUserClientCreator` names the process.

| Phase | 5 s samples |
|---|---|
| model loaded, idle | exactly 0.0000 (20 samples) |
| generating, 33 s, 1,545 tokens | 0.94–0.97; 0.028 and 0.58 in the two partial samples at the ends |
| after the end | 0.0000 |
| Claude Code, Codex and Pi, working or idle | no GPU client at all |

A second run read the same thing through the app's own sampler (`activityProcesses`). Ollama's subtree GPU time rose
26.89 → 30.84 → 34.68 s across 5 s samples, a fraction of about 0.78.

**Threshold: `busyGPUFraction = 0.05`.** It is far below every generating sample and far above idle (0). The GPU is read
only for the local-model chips. Terminal agents have no GPU client, so their reading stays CPU only.

LM Studio and `llama-server` on their own were not measured. They use the same reader and threshold, because both run
llama.cpp or MLX on the same GPU.

## Checks (T030)

- **SC-003 (derived, not watched in the app):** the 33 s Ollama generation above, put through the classifier's rules,
  gives "working" from the second busy sample (about 10 s in). It gives "idle" 45 s after the last busy sample, which is
  within the 60 s required.
- **SC-002 (not met for one long answer):** Pi's 55 s answer showed CPU of 0.008–0.045, mostly under the 0.03
  threshold. Its session file was written at the start and the end only. In an interactive Pi session, the turn's
  first write plus the 45 s quiet period would cover about the first 45–55 s of an answer. A longer single answer
  still reads idle until its end write. In `pi -p` the start write falls in the 25 s start-up window, where nothing
  counts as work. README Limits keeps this case.
