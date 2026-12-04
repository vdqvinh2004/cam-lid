# How CamLid sees agents

CamLid observes agents from outside only ([ADR 0002](adr/0002-observer-only-agent-activity.md)). It installs no
hooks, plugins or wrappers and never edits an agent's configuration. Only agents you select in Settings › Agents can
keep the Mac awake.

- Orca: read-only `orca` CLI status of its panes.
- Terminal agents: Claude Code, Codex, OpenCode, Freebuff, Codebuff, Pi, Copilot CLI, Gemini CLI, Qwen Code, Cursor
  CLI, Kiro CLI, Droid, Crush, Auggie, Continue CLI, Kilo Code CLI, Cline CLI, OpenHands, Mistral Vibe, Aider, Amp,
  Goose and Antigravity's `agy`. Working or idle is estimated from the CPU activity of the agent and its child
  processes, shown as "(estimated)" ([spec 015](../specs/015-agent-activity-observer/spec.md)). The threshold was
  measured for Claude Code, Codex and OpenCode; the others use the same threshold, unmeasured. CPU in an agent's
  first 25 seconds after launch is not counted as work. Only agents you select in Settings › Agents can keep the
  Mac awake.
- Claude Code, Codex and Pi also count as working for a moment after they write their own session file. CamLid
  reads only the file's modification time, never its contents
  ([spec 037](../specs/037-agent-signal-accuracy/calibration.md)). Activity shows which signal decided "working":
  CPU, GPU, session files or chat panel.
- Local models: Ollama, LM Studio and llama.cpp server (`llama-server`) are judged by the GPU time of the server and
  its child processes, as well as by CPU. The GPU time is read from the I/O Registry, which needs no permission. This
  was measured with Ollama only.
- An agent run in an IDE's integrated terminal (VS Code, Cursor, JetBrains, Zed…) is a terminal agent and counts under
  its own name.
- An IDE's own agent shows as a chip of that IDE (VS Code, Cursor, Windsurf, Antigravity). The Claude Code and Codex
  extensions start their CLI with no terminal under the editor's helper process, and VS Code's built-in Copilot runs as
  `copilot-runtime`; CamLid counts such a process, and its CPU, for the IDE
  ([ADR 0002](adr/0002-observer-only-agent-activity.md), amendment 2026-11-28). It was checked on a real VS Code
  1.148 with the Claude Code extension, idle only; Cursor, Windsurf and Antigravity use the same rule on their helper
  names and were not checked on a real install.
- Agent panels that run inside the editor's own process (Copilot Chat, Cursor's agent, Windsurf Cascade, Cline and Roo
  in the editor) have no process of their own. For VS Code, Cursor, Devin (Windsurf), Kiro and Zed, CamLid samples the CPU
  of the editor's application and its helpers (not of what runs under them) as that editor's activity. It is an
  estimate that also rises while the editor does other work, and each editor has its own threshold (0.10 for VS Code
  and Kiro, 0.15 for Cursor, Devin and Zed). Seen end to end on real installs: a VS Code Copilot Chat answer took the
  editor from 0.00 to 0.35–0.47 of a core and the chip read "working" about 6 seconds later, then "idle" about 45
  seconds after the answer ended; a Cursor agent answer 0.25–0.6; a Devin local-agent answer 0.35–0.79 (its own
  `devin acp` processes stayed near 0); a Zed agent answer with a ChatGPT subscription 0.28–0.39, with no other
  process. Kiro's answer showed only a few seconds at 0.07–0.29, close to its threshold, so a short answer there can
  be missed. Like every agent, an editor holds the Mac awake only if you select it in Settings › Agents.
- **VS Code can also be read more exactly, with the Accessibility permission.** While Copilot writes an answer, the
  chat shows a Cancel button (seen on VS Code 1.148, English); when CamLid sees it, VS Code counts as working at once,
  before its CPU shows it. In tests the button appeared as the prompt was sent and went when the answer ended; a wait
  on the network with low CPU was not seen. CamLid asks for Accessibility only while VS Code is selected in
  Settings › Agents, never at launch, and says what it is for there. It reads the role and description of buttons in
  VS Code's window, no text, titles or values, and clicks nothing. To let it, CamLid switches on VS Code's accessibility
  tree (as a screen reader does; it stays on until VS Code restarts), which cost VS Code about 0.01 of a core in a
  test. Without the permission, or in another language, the CPU estimate above is used.
- An agent started inside Orca's terminal is counted as Orca's, not under its own name; run it outside Orca to see it
  under its own name.
- Watched programs: optional rules that keep the Mac awake while a given program runs.

## Accuracy

Agent activity for terminal agents is an estimate: a model thinking silently for a long time can look idle. Claude Code, Codex, OpenCode, Antigravity, Pi, Copilot CLI and Kiro CLI were measured while working on 2026-11-28 (Copilot has its own, lower threshold because it waits on the network); for the others only an idle agent was measured (signed out) and Codebuff read above the threshold, so a Codebuff left open may hold the Mac awake: deselect it in Settings › Agents if it does. A long answer from a network-bound agent such as Pi can show almost no CPU and look idle. The session-file signal covers a turn's steps and about the first 45 seconds of one answer, because these agents write between steps and not while an answer streams. Two Claude Code or Pi sessions in the same folder count each other's writes.
