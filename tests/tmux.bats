#!/usr/bin/env bats
# pigeon.tmux: the look options, the formats your status line references,
# the AFK key and the visit hooks.

load helpers

setup() {
	pigeon_test_setup
	load_pigeon_tmux
}

teardown() {
	pigeon_test_teardown
}

@test "the look options get their defaults" {
	[ "$(tmux show-options -gv @pigeon-needs-input-style)" = 'bg=yellow,fg=black' ]
	[ "$(tmux show-options -gv @pigeon-needs-approval-style)" = 'bg=magenta,fg=black' ]
	[ "$(tmux show-options -gv @pigeon-done-style)" = 'bg=red,fg=black' ]
	[ "$(tmux show-options -gv @pigeon-running-style)" = 'bg=green,fg=black' ]
	[ "$(tmux show-options -gv @pigeon-running-marker)" = '…' ]
	[ "$(tmux show-options -gv @pigeon-afk-indicator)" = '#[fg=#ffcc00]AFK ' ]
	[ "$(tmux show-options -gv @pigeon-afk-key)" = BSpace ]
	[ "$(tmux show-options -gv @pigeon-afk)" = 0 ]
}

@test "a look option you set, before or after loading, is kept" {
	kill_test_server
	pigeon_test_setup
	tmux set-option -g @pigeon-done-style 'bg=magenta'
	load_pigeon_tmux
	[ "$(tmux show-options -gv @pigeon-done-style)" = 'bg=magenta' ]
	tmux set-option -g @pigeon-needs-input-style 'bg=blue'
	load_pigeon_tmux
	[ "$(tmux show-options -gv @pigeon-needs-input-style)" = 'bg=blue' ]
}

@test "needs-input: the tab gets the needs-input style" {
	p=$(new_window w1)
	w=$(window_of "$p")
	pstate "$p" claude needs-input --wait x
	[ "$(fmt "$w" tab)" = '#[bg=yellow,fg=black]' ]
}

@test "done: the tab gets the done style" {
	p=$(new_window w1)
	w=$(window_of "$p")
	pstate "$p" claude done
	[ "$(fmt "$w" tab)" = '#[bg=red,fg=black]' ]
}

@test "needs-approval: a pane that holds a hangman request gets the needs-approval style" {
	p=$(new_window w1)
	w=$(window_of "$p")
	pstate "$p" claude running
	phangman "$p" wait K7QX
	[ "$(fmt "$w" tab)" = '#[bg=magenta,fg=black]' ]
	# The agent runs underneath, but a colored tab shows no marker.
	[ "$(fmt "$w" running)" = "" ]
	phangman "$p" end K7QX
	[ "$(fmt "$w" tab)" = "" ]
	[ "$(fmt "$w" running)" = '…' ]
}

@test "precedence: needs-input beats needs-approval, which beats done" {
	a=$(new_window w1)
	w=$(window_of "$a")
	b=$(split "$a")
	c=$(split "$a")
	pstate "$a" claude done
	phangman "$b" wait K7QX
	[ "$(fmt "$w" tab)" = '#[bg=magenta,fg=black]' ]
	pstate "$c" pi needs-input --wait x
	[ "$(fmt "$w" tab)" = '#[bg=yellow,fg=black]' ]
	pstate "$c" pi running
	[ "$(fmt "$w" tab)" = '#[bg=magenta,fg=black]' ]
	phangman "$b" end K7QX
	[ "$(fmt "$w" tab)" = '#[bg=red,fg=black]' ]
}

@test "running: the marker, and no style" {
	p=$(new_window w1)
	w=$(window_of "$p")
	pstate "$p" claude running
	[ "$(fmt "$w" tab)" = "" ]
	[ "$(fmt "$w" running)" = '…' ]
}

@test "off: no style and no marker" {
	p=$(new_window w1)
	w=$(window_of "$p")
	pstate "$p" claude done
	pstate "$p" claude off
	[ "$(fmt "$w" tab)" = "" ]
	[ "$(fmt "$w" running)" = "" ]
}

@test "precedence: needs-input beats done, whichever came first" {
	a=$(new_window w1)
	w=$(window_of "$a")
	b=$(split "$a")
	pstate "$a" claude done
	pstate "$b" pi needs-input --wait x
	[ "$(fmt "$w" tab)" = '#[bg=yellow,fg=black]' ]
	pstate "$b" pi running
	pstate "$b" pi needs-input --wait y
	pstate "$a" claude running
	pstate "$a" claude done
	[ "$(fmt "$w" tab)" = '#[bg=yellow,fg=black]' ]
}

@test "precedence: done beats running, so a colored tab shows no marker" {
	a=$(new_window w1)
	w=$(window_of "$a")
	b=$(split "$a")
	pstate "$a" claude running
	pstate "$b" pi done
	[ "$(fmt "$w" tab)" = '#[bg=red,fg=black]' ]
	[ "$(fmt "$w" running)" = "" ]
	pstate "$b" pi off
	[ "$(fmt "$w" running)" = '…' ]
}

@test "the pane loop visits the active pane too" {
	# A stray comma in #{P:...} would make it skip the active pane.
	a=$(new_window w1)
	w=$(window_of "$a")
	split "$a" >/dev/null
	[ "$(tmux display-message -p -t "$w" '#{pane_id}')" = "$a" ]
	pstate "$a" claude done
	[ "$(fmt "$w" tab)" = '#[bg=red,fg=black]' ]
}

@test "a transition nobody saw colors the tab until a client views the window" {
	attach_viewer
	p=$(new_window w1)
	w=$(window_of "$p")
	pstate "$p" claude done
	[ "$(fmt "$w" tab)" = '#[bg=red,fg=black]' ]
	tmux select-window -t "$w"
	[ "$(opt "$w" @pigeon-attn)" = "" ]
	tmux select-window -t s:0
	[ "$(fmt "$w" tab)" = "" ]
	# The pane is still done: attention is the window's, state is the agent's.
	[ "$(opt "$p" @pigeon-state)" = done ]
}

@test "a transition you watch colors nothing" {
	attach_viewer
	pstate %0 claude needs-input --wait x
	tmux new-window -t s -n w1 "$PANE_CMD"
	[ "$(fmt @0 tab)" = "" ]
}

@test "switching the client to another session clears that session's window" {
	attach_viewer
	tmux new-session -d -s t -n t0 "$PANE_CMD"
	p=$(tmux display-message -p -t t:0 '#{pane_id}')
	pstate "$p" claude done
	[ "$(opt t:0 @pigeon-attn)" = 1 ]
	tmux switch-client -c "$(tmux list-clients -F '#{client_name}')" -t t
	[ "$(opt t:0 @pigeon-attn)" = "" ]
}

@test "attaching to a session clears the window it shows" {
	pstate %0 claude done
	[ "$(opt @0 @pigeon-attn)" = 1 ]
	attach_viewer
	[ "$(opt @0 @pigeon-attn)" = "" ]
}

@test "with no client attached, changing windows clears nothing" {
	p=$(new_window w1)
	w=$(window_of "$p")
	pstate "$p" claude done
	tmux select-window -t "$w"
	[ "$(opt "$w" @pigeon-attn)" = 1 ]
}

@test "the visit hooks leave other hooks at other indexes alone" {
	tmux set-hook -g 'session-window-changed[100]' 'set-option -w @job-done 0'
	load_pigeon_tmux
	[ "$(tmux show-hooks -g | grep -c '^session-window-changed')" -eq 2 ]
}

@test "a killed pane drops out of the formats" {
	a=$(new_window w1)
	w=$(window_of "$a")
	b=$(split "$a")
	pstate "$a" claude running
	pstate "$b" pi needs-input --wait x
	tmux kill-pane -t "$b"
	[ "$(fmt "$w" tab)" = "" ]
	[ "$(fmt "$w" running)" = '…' ]
}

@test "loading again sets each hook and the key once, and keeps manual AFK" {
	tmux set-option -g @pigeon-afk 1
	load_pigeon_tmux
	load_pigeon_tmux
	[ "$(tmux show-hooks -g | grep -c '\[110\]')" -eq 3 ]
	[ "$(tmux list-keys -T prefix | grep -c '@pigeon-afk')" -eq 1 ]
	[ "$(tmux list-keys -T prefix | grep -c 'pigeon panes --popup')" -eq 1 ]
	[ "$(tmux show-options -gv @pigeon-afk)" = 1 ]
}

@test "the panes key opens the list in a popup, on the client that pressed it" {
	[ "$(tmux show-options -gv @pigeon-panes-key)" = P ]
	tmux list-keys -T prefix P | grep -qF 'run-shell -b "#{q:@pigeon-root}/bin/pigeon panes --popup #{q:client_name}"'
}

@test "a changed panes key replaces the old binding, but not one you rebound" {
	tmux set-option -g @pigeon-panes-key F12
	load_pigeon_tmux
	[ "$(tmux list-keys -T prefix | grep -c 'pigeon panes --popup')" -eq 1 ]
	tmux list-keys -T prefix F12 | grep -q 'pigeon panes --popup'
	[ -z "$(tmux list-keys -T prefix P 2>/dev/null)" ]
	# You bind F12 to something else; Pigeon leaves it be.
	tmux bind-key -T prefix F12 display-message mine
	tmux set-option -g @pigeon-panes-key F11
	load_pigeon_tmux
	tmux list-keys -T prefix F12 | grep -q 'display-message mine'
}

@test "a changed AFK key replaces the old binding, but not one you rebound" {
	tmux set-option -g @pigeon-afk-key F12
	load_pigeon_tmux
	[ "$(tmux list-keys -T prefix | grep -c '@pigeon-afk')" -eq 1 ]
	tmux list-keys -T prefix F12 | grep -q '@pigeon-afk'
	[ -z "$(tmux list-keys -T prefix BSpace 2>/dev/null)" ]
	# You bind F12 to something else; Pigeon leaves it be.
	tmux bind-key -T prefix F12 display-message mine
	tmux set-option -g @pigeon-afk-key F11
	load_pigeon_tmux
	tmux list-keys -T prefix F12 | grep -q 'display-message mine'
}

@test "the AFK indicator shows only while manual AFK is on" {
	[ "$(tmux display-message -p '#{E:@pigeon-fmt-afk}')" = "" ]
	tmux set-option -g @pigeon-afk 1
	[ "$(tmux display-message -p '#{E:@pigeon-fmt-afk}')" = '#[fg=#ffcc00]AFK ' ]
}

@test "without pigeon.tmux, the references expand to nothing" {
	kill_test_server
	pigeon_test_setup
	pstate %0 claude done
	[ "$(fmt @0 tab)" = "" ]
	[ "$(fmt @0 running)" = "" ]
	[ "$(tmux display-message -p '#{E:@pigeon-fmt-afk}')" = "" ]
}

@test "a style you change takes effect without loading again" {
	p=$(new_window w1)
	pstate "$p" claude done
	tmux set-option -g @pigeon-done-style 'bg=magenta,fg=white'
	[ "$(fmt "$(window_of "$p")" tab)" = '#[bg=magenta,fg=white]' ]
}

# The rest draw a real status line, with formats like the README's.
use_readme_formats() {
	tmux set-option -g status-left '[#S] #{E:@pigeon-fmt-afk}'
	tmux set-option -gw window-status-format '#{E:@pigeon-fmt-tab}<#I:#W>#{E:@pigeon-fmt-running}#[default]'
	tmux set-option -gw window-status-current-format '*<#I:#W>#{E:@pigeon-fmt-running}#[default]'
	tmux set-option -g status-interval 0
}

# afk_is VALUE: true when manual AFK is VALUE.
afk_is() {
	[ "$(tmux show-options -gv @pigeon-afk)" = "$1" ]
}

@test "drawn: yellow, then red, until the window is viewed" {
	use_readme_formats
	attach_viewer
	p=$(new_window w1)
	pstate "$p" claude needs-input --wait x
	wait_for "the yellow tab" viewer_shows $'\033[43m<1:w1>'
	pstate "$p" claude running
	wait_for "the running marker" viewer_shows '<1:w1>…'
	pstate "$p" claude done
	wait_for "the red tab" viewer_shows $'\033[41m<1:w1>'
	tmux select-window -t s:1
	tmux select-window -t s:0
	wait_for "the plain tab" viewer_shows ' <1:w1>'
	viewer_lacks $'\033[41m<1:w1>'
}

@test "drawn: magenta while a hangman request waits, until the window is viewed" {
	use_readme_formats
	attach_viewer
	p=$(new_window w1)
	pstate "$p" claude running
	phangman "$p" wait K7QX
	wait_for "the magenta tab" viewer_shows $'\033[45m<1:w1>'
	tmux select-window -t s:1
	tmux select-window -t s:0
	wait_for "the tab with the marker" viewer_shows ' <1:w1>…'
	viewer_lacks $'\033[45m<1:w1>'
}

@test "drawn: the marker in the current window too" {
	use_readme_formats
	attach_viewer
	pstate %0 claude running
	wait_for "the marker on the current tab" viewer_shows '*<0:w0>…'
}

@test "drawn: <prefix> BSpace toggles AFK and its indicator" {
	use_readme_formats
	attach_viewer
	viewer_press C-b BSpace
	wait_for "the AFK indicator" viewer_shows 'AFK '
	[ "$(tmux show-options -gv @pigeon-afk)" = 1 ]
	viewer_press C-b BSpace
	wait_for "manual AFK off" afk_is 0
	wait_for "the indicator gone" viewer_lacks 'AFK '
}
