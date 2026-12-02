# Feature Specification: More accurate agent activity: session-file writes and GPU time

**Status:** Draft 2026-12-02. From the feature review of 2026-12-02 (items 7 and 9). Not implemented.

## Goal

Fewer "idle" readings while an agent is in fact working. This affects two cases: an agent that waits on the network
with little CPU (Pi, Copilot CLI, a long model answer), and a local model that runs on the GPU (Ollama, LM Studio).

## Before this change (read in the code and specs, 2026-12-02)

- Terminal agents are judged by the CPU of the agent and its children, labelled "(estimated)" (spec 015).
- The session-file signal was built (`SessionActivityProbe`, newest modification time, contents never read) and then
  dropped after calibration on 2026-10-31. The interactive Claude Code sessions measured then wrote no transcript under
  `~/.claude/projects` until the run ended ([calibration](../015-agent-activity-observer/calibration.md)).
- README Limits: "A long answer from a network-bound agent such as Pi can show almost no CPU and look idle."
- No GPU signal exists. On this Mac, `AGXDeviceUserClient` entries in the registry carry `IOUserClientCreator`
  ("pid N, name") and `AppUsage` with `accumulatedGPUTime`, readable without root (checked 2026-12-02, 67 clients).

## Evidence from other projects (their documentation, not verified here)

- [other app], [other app], [other app] and [other app] judge Claude Code and Codex by transcript writes; [other app] judges Codex by
  its session files by default.
- [other app] detects about 40 tools, including Ollama and LM Studio, by process and GPU activity.

## Decisions

- **D1. Re-measure first.** For Claude Code, Codex, OpenCode, Gemini CLI, Pi and Copilot CLI, at their current
  versions: during a turn, does the newest modification time under the agent's own session folder advance at least
  every 60 seconds, and stop when the agent is idle? The session-file signal comes back only for agents where it
  does. The result is recorded in this folder, as spec 015's calibration was.
- **D2. How it combines.** Session-file activity counts as "working" alongside CPU (either one is enough), only for the
  agents D1 passes. It never reads file contents. Confidence stays "inferred", as ADR 0002 requires.
- **D3. GPU signal.** For a process already counted as an agent or a watched program, a rise in its
  `accumulatedGPUTime` above a threshold counts as working. The threshold comes from a measurement (T010), not a guess.
- **D4. Local models.** New opt-in chips in Settings › Agents: Ollama, LM Studio and llama.cpp server (`llama-server`).
  These are judged by GPU and CPU only, because a model server stays running while idle. Off by default. *Recommended.*
- **D5. Waiting for the user.** Not attempted. A pending permission prompt cannot be seen from outside without hooks,
  which ADR 0002 forbids. The README keeps saying so.

## Requirements

- **FR-001** Calibration record for D1, with versions, dates and timelines.
- **FR-002** The session-file signal re-enabled per agent by a constant list, with the directories fixed in code.
  Directory scans stay bounded as in spec 015.
- **FR-003** GPU reader behind a protocol with a fake: per-PID `accumulatedGPUTime` from the registry, read at the
  agent sampler's interval. No root and no new permission.
- **FR-004** The local-model chips of D4, with their own thresholds.
- **FR-005** The activity row says which signal decided "working" (CPU, files or GPU), so the user can see why.
- **FR-006** No content of any file or GPU workload is read or stored. Activity stores only the signal name.

## Success criteria

- **SC-001** D1 timelines recorded for the six agents. The signal is on only for those that pass.
- **SC-002** A Pi or Copilot answer that showed "idle" by CPU alone shows "working" with the file signal, if D1 passed
  for it. Recorded here.
- **SC-003** An Ollama generation of at least 30 seconds shows "working" and returns to idle within 60 seconds of the
  end. Recorded here.
- **SC-004** Unit tests: OR rule, per-agent enablement, GPU delta threshold, parse of the `IOUserClientCreator` and
  `AppUsage` values, unreadable registry gives "unknown", not "idle".

## Out of scope

Hooks, plugins, reading transcripts' contents, network traffic per process, waiting-for-permission detection.
