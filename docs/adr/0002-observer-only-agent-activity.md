# ADR 0002: Agents are observed from outside only; activity is inferred

- **Status:** Accepted (owner decision, 2026-10-31). Amended by [ADR 0006](0006-command-wrapper-amends-observer-only.md)
  (2026-11-05): `camlid run -- <command>` may keep the Mac awake for a command the user starts; agents stay observed.
- **Affects:** spec 004 (agent integration), spec 015 (agent activity observer), spec 018 (`camlid run`)

## Context
Auto needs to know whether an agent is working or finished. Orca reports this; agents run directly in a terminal
(Claude Code, Codex, OpenCode) do not, unless CamLid installs hooks, plugins or wrappers into them. Most users run
these CLIs directly.

## Decision
1. CamLid stays a pure outside observer. It never installs hooks, plugins or wrappers, never changes an agent's
   configuration or environment, and never takes part in an agent's process.
2. For directly run agents, working or idle is inferred from what the agent already produces: process lifetime and CPU
   activity of the agent and its descendants (session-file times were dropped after calibration). This evidence is a new kind, `activity`, capped at `inferred` confidence and labelled
   as an estimate; it may arm Auto.
3. Claude Code is supported again (observation only).

## Consequences
- Auto works for directly run agents without touching them; accuracy is lower than lifecycle events, mainly when a
  model thinks for a long time with no visible activity. Thresholds are calibrated on real sessions (spec 015 T401).
- Spec 004 tasks that install integrations (T003, T004, T005, T007, T011) are closed by this decision.

## Amendment (2026-11-09): one skill file in the home folder

Decision 1 is amended for one file. [Spec 022](../../specs/022-agent-skill/spec.md) lets the user choose, with a button in
Settings › General, to have CamLid write `~/.agents/skills/camlid/SKILL.md` in the user's home folder. CamLid writes
that file only when the user presses the button, never at launch, and never overwrites a file it did not write. The skill
is a plain instruction file that agents read. It is not a hook, plugin, wrapper or agent configuration, and it never takes
part in an agent's process. Everything else in decision 1 stands.

## Amendment (2026-11-28): an editor's own agent

Observation stays from outside: CamLid reads the process table (names, parents, terminal, CPU time) and nothing of the
agent. One rule is widened. A process of a known agent with no terminal used to be ignored, because a headless agent
started by a daemon or plugin is not the owner's work. An editor's extension is different: the Claude Code and Codex
extensions start their CLI with no terminal under the editor's helper process (`Code Helper (Plugin)` in VS Code, seen on
VS Code 1.148 with the Claude Code extension 2.1.332), and VS Code's built-in Copilot runs as `copilot-runtime` under a
`Code Helper`. Such a process, with an editor's helper among its ancestors, is counted, with its CPU, under that editor's
own provider (VS Code, Cursor, Windsurf, Antigravity) and not under the agent's, so the editor shows as one chip and the
agent's chip is not left reading "Unknown" for as long as the editor is open. A headless agent with no editor above it is
still ignored, and anything under Orca still counts as Orca. Agents that run inside the editor's own process (Copilot
Chat, Cursor's editor agent, Windsurf Cascade, Cline and Roo in the editor) have no process of their own. For those, a
second signal is read from outside in the same way: the CPU time of the editor's application process and its direct
helpers (renderer, GPU, extension host; not what runs under them, which has its own chip), sampled as one task of that
editor against a threshold of its own. It cannot tell an agent from other editor work, so it is an estimate, shown as
such and used only for an editor the user selected. On VS Code 1.148, a Copilot Chat answer raised it from 0.00 to
0.35–0.47 of a core while `copilot-runtime` stayed near 0.01; the process-table rule above would have missed it.

A third signal exists for VS Code only, and it reverses an earlier removal: the Accessibility permission, which CamLid
did not need after Orca's UI observation was retired, is needed again. While Copilot writes an answer the chat shows a
button described `Cancel (⌃Escape)` (VS Code 1.148, English), and nothing else shows it. With the permission, CamLid reads
the role and description of the buttons in VS Code's window and treats that button as certain evidence of work; without it,
or when the button is not found, the CPU estimate stands. The rules that keep this an observation: it is asked for only
while VS Code is selected in Settings › Agents and never at launch; it reads no text, title or value, performs no action and
takes no screenshot; and a test host never inspects a real app. To read Chromium's tree CamLid sets `AXManualAccessibility`
on VS Code, as a screen reader does; that is a change to the observed app's state (it persists until VS Code restarts),
which cost it about 0.01 of a core in a test, and it is the one point where this signal is not purely passive.
