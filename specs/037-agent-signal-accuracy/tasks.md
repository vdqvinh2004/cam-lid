# Tasks: Session-file writes and GPU time as activity signals

**Feature context:** `037-agent-signal-accuracy` · **Status:** 0/11 checked. Sources: [spec.md](spec.md).

## Phase 1 — Measurements (D1, D3)

- [ ] T001 Session-folder timelines for Claude Code, Codex, OpenCode, Gemini CLI, Pi and Copilot CLI at their current versions: newest mtime every 5 s during a turn and while idle. Record in `calibration.md` here.
- [ ] T002 Decide per agent: on or off. Record in spec.md D1.
- [ ] T010 GPU timelines: Ollama and LM Studio generating and idle; a terminal agent working and idle. Pick thresholds.

## Phase 2 — Signals (FR-002 to FR-005)

- [ ] T020 Re-enable `SessionActivityProbe` for the agents T002 allows, combined with CPU by OR.
- [ ] T021 GPU reader from `AGXDeviceUserClient` (`IOUserClientCreator`, `AppUsage.accumulatedGPUTime`), with a fake.
- [ ] T022 Ollama, LM Studio and `llama-server` chips, off by default, judged by GPU and CPU.
- [ ] T023 Activity row and `camlid status` name the deciding signal.
- [ ] T024 Unit tests for SC-004.

## Phase 3 — Checks

- [ ] T030 SC-002 and SC-003, recorded here.
- [ ] T031 README Agents and Limits sections updated.
