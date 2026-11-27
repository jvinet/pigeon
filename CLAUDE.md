# CLAUDE.md

@AGENTS.md

<!--
AGENTS.md (imported above) is the cross-tool single source of truth for every AI
coding agent. Claude Code does not read AGENTS.md natively, so this file imports
it and holds only Claude Code-specific extras. Put repo guidance in AGENTS.md,
not here.
-->

## Claude Code-specific notes

- Your Bash tool runs each command in a new session with no controlling
  terminal, but it inherits `TMUX` and `TMUX_PANE` from the pane Claude Code
  runs in. `bin/pigeon` run from it talks to that tmux server: see *Testing* in
  AGENTS.md.
