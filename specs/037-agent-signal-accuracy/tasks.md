# Tasks: Session-file writes and GPU time as activity signals

**Feature context:** `037-agent-signal-accuracy` · **Status:** 10/10 checked (T030 partly: SC-002 not met for one long answer). Sources: [spec.md](spec.md), [calibration.md](calibration.md).

## Phase 1 — Measurements (D1, D3)

- [x] T001 Session-folder timelines for Claude Code, Codex, OpenCode, Gemini CLI, Pi and Copilot CLI at their current versions: newest mtime every 5 s during a turn and while idle. Record in `calibration.md` here.
- [x] T002 Decide per agent: on or off. Record in spec.md D1.
- [x] T010 GPU timelines: Ollama and LM Studio generating and idle; a terminal agent working and idle. Pick thresholds.

## Phase 2 — Signals (FR-002 to FR-005)

- [x] T020 Re-enable a session-file signal (`SessionFileActivity`; the old `SessionActivityProbe` was gone) for the agents T002 allows, combined with CPU by OR.
- [x] T021 GPU reader from `AGXDeviceUserClient` (`IOUserClientCreator`, `AppUsage.accumulatedGPUTime`), with a fake.
- [x] T022 Ollama, LM Studio and `llama-server` chips, off by default, judged by GPU and CPU.
- [x] T023 Activity row and `camlid status` name the deciding signal.
- [x] T024 Unit tests for SC-004.

## Phase 3 — Checks

- [x] T030 SC-002 and SC-003, recorded in calibration.md. SC-003 is derived from the measured timeline; SC-002 is not met for a single long answer.
- [x] T031 README Agents and Limits sections updated.
