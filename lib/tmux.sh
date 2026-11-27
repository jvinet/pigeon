# shellcheck shell=bash
# tmux helpers. tmux finds its server from $TMUX, so every call here reaches
# the server of the pane the agent runs in.

# pigeon_tmux_value TEXT: sets REPLY to TEXT made safe as one argument of a
# tmux command. tmux ends a command at an argument that ends with ";", and
# drops the ";" (measured on tmux 3.8), so a trailing ";" is escaped as "\;",
# which tmux turns back into ";".
pigeon_tmux_value() {
	REPLY=$1
	case $REPLY in
	*\;) REPLY="${REPLY%?}\\;" ;;
	esac
}

# pigeon_in_tmux: true when the process runs inside a tmux pane.
pigeon_in_tmux() {
	[ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ]
}
