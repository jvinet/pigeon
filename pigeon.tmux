#!/usr/bin/env bash
# Pigeon's tmux entry point. TPM runs it for `set -g @plugin '.../pigeon'`;
# without TPM, add one line anywhere in ~/.tmux.conf:
#
#   run-shell '/path/to/pigeon/pigeon.tmux'
#
# Running it again is safe, and `tmux source-file` does. It sets:
#
# - the look options, only those you haven't set (see the README);
# - three format options, which your own formats reference with #{E:...}:
#     #{E:@pigeon-fmt-tab}      in window-status-format: the needs-input,
#                               needs-approval or done style, until the
#                               window is viewed
#     #{E:@pigeon-fmt-running}  in both window-status formats: the marker
#                               while an agent in the window runs
#     #{E:@pigeon-fmt-afk}      in status-left: the AFK indicator
# - the AFK key: <prefix> then @pigeon-afk-key (default BSpace);
# - the panes key: <prefix> then @pigeon-panes-key (default P), which opens
#   `pigeon panes` in a popup;
# - hooks at index 110 that clear a window's attention once a client views it.
#
# It never rewrites your options, so where the line sits doesn't matter.
# Without Pigeon loaded, each #{E:@pigeon-fmt-...} expands to nothing.

set -u

here=${BASH_SOURCE[0]%/*}
[ "$here" != "${BASH_SOURCE[0]}" ] || here=.
root=$(cd "$here" && pwd -P) || exit 1

# set_default OPTION VALUE: sets a global option only if it isn't set.
set_default() {
	if [ -z "$(tmux show-options -gqv "$1")" ]; then
		tmux set-option -g "$1" "$2"
	fi
}

set_default @pigeon-needs-input-style 'bg=yellow,fg=black'
set_default @pigeon-needs-approval-style 'bg=magenta,fg=black'
set_default @pigeon-done-style 'bg=red,fg=black'
# Only the panes list uses this one: a running tab shows the marker instead.
set_default @pigeon-running-style 'bg=green,fg=black'
set_default @pigeon-running-marker '…'
set_default @pigeon-afk-indicator '#[fg=#ffcc00]AFK '
set_default @pigeon-afk-key BSpace
set_default @pigeon-panes-key P
set_default @pigeon-afk 0

# A format that is non-empty when a pane of the window is in state $1. P:
# takes one argument here: a second one is the format for the active pane,
# so a stray comma at this level would silently skip the active pane.
any_pane() {
	printf '#{P:#{?#{==:#{@pigeon-state},%s},1,}}' "$1"
}

# Non-empty when a pane of the window holds a hangman request: needs-approval
# is the pane's @pigeon-hold, not a value of its @pigeon-state, so the agent's
# own state stays underneath (lib/hooks/hangman.sh).
any_held='#{P:#{?@pigeon-hold,1,}}'

# The look options are referenced by name, not pasted in. A style's commas
# would split the conditional around it, and a changed style takes effect at
# the next redraw. Needs-input beats needs-approval, which beats done, and
# each needs the window's attention, which only a change nobody watched sets.
fmt_tab="#{?#{@pigeon-attn},#{?$(any_pane needs-input),#[#{@pigeon-needs-input-style}],#{?$any_held,#[#{@pigeon-needs-approval-style}],#{?$(any_pane done),#[#{@pigeon-done-style}],}}},}"
# Done beats running: a tab that shows a color shows no marker.
fmt_running="#{?$(any_pane running),#{?#{E:@pigeon-fmt-tab},,#{@pigeon-running-marker}},}"
fmt_afk='#{?#{==:#{@pigeon-afk},1},#{@pigeon-afk-indicator},}'

tmux set-option -g @pigeon-root "$root" \; \
	set-option -g @pigeon-fmt-tab "$fmt_tab" \; \
	set-option -g @pigeon-fmt-running "$fmt_running" \; \
	set-option -g @pigeon-fmt-afk "$fmt_afk"

# bind_key NAME MARK COMMAND...: binds <prefix> then @pigeon-NAME-key to
# COMMAND, and records the key in @pigeon-NAME-key-bound. A key that changed
# since the last run is unbound, but only if its binding still holds MARK,
# and so is still Pigeon's.
bind_key() {
	local name=$1 mark=$2 key bound
	shift 2
	key=$(tmux show-options -gqv "@pigeon-$name-key")
	bound=$(tmux show-options -gqv "@pigeon-$name-key-bound")
	if [ -n "$bound" ] && [ "$bound" != "$key" ]; then
		case $(tmux list-keys -T prefix "$bound" 2>/dev/null) in
		*"$mark"*) tmux unbind-key -T prefix "$bound" ;;
		esac
	fi
	tmux bind-key -T prefix "$key" "$@" \; set-option -g "@pigeon-$name-key-bound" "$key"
}

# The AFK key toggles manual AFK, with no shell.
bind_key afk @pigeon-afk set-option -gF @pigeon-afk '#{?#{==:#{@pigeon-afk},1},0,1}' '\;' refresh-client -S
# The panes key opens `pigeon panes` in a popup on the client that pressed
# it. That client's name reaches the popup only through run-shell, which
# expands formats: display-popup expands neither its command nor its -e
# values, and a command run in a popup can't tell which client shows it
# (premise V10). #{q:} quotes each value for sh.
bind_key panes 'pigeon panes --popup' \
	run-shell -b '#{q:@pigeon-root}/bin/pigeon panes --popup #{q:client_name}'

# Clear a window's attention once a client views it. Each hook runs in the
# context of the window now being viewed (premise V5). It also fires when no
# client is attached, so it acts only while one views the window.
visit="if-shell -F '#{&&:#{window_active_clients},#{@pigeon-attn}}' 'set-option -wqu @pigeon-attn'"
tmux set-hook -g 'session-window-changed[110]' "$visit" \; \
	set-hook -g 'client-session-changed[110]' "$visit" \; \
	set-hook -g 'client-attached[110]' "$visit"
