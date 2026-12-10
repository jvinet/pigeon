#!/usr/bin/env bats
# pigeon panes: the panes with an agent, as a list to pick one from, and the
# popup that <prefix> P opens it in.

load helpers

setup() {
	pigeon_test_setup
	load_pigeon_tmux
}

teardown() {
	pigeon_test_teardown
}

# The list's footer: once it shows, the list has been drawn.
FOOTER='not seen yet'

# start_list COMMAND...: runs COMMAND, which starts the list in a pane and
# prints the pane's id, and waits until the list is drawn. LIST is the pane.
start_list() {
	LIST=$("$@")
	wait_for "the list to draw" list_shows "$FOOTER"
}

# open_list [ARGS]: runs `pigeon panes ARGS` on a terminal, in a new window
# "list" of session s that no client views.
open_list() {
	start_list tmux new-window -d -P -F '#{pane_id}' -t s -n list -c "$PANE_DIR" "$PIGEON" panes "$@"
}

# list_screen: the list as drawn, without its colors.
list_screen() {
	tmux -u capture-pane -p -t "$LIST"
}

# list_shows TEXT: true when the list shows TEXT.
list_shows() {
	case $(list_screen) in *"$1"*) return 0 ;; esac
	return 1
}

# list_row PANE: the line of the list that shows PANE.
list_row() {
	list_screen | grep -E "^ $1 "
}

# row_listed PANE: true when the list shows PANE's row.
row_listed() {
	[ -n "$(list_row "$1")" ]
}

# row_shows PANE TEXT: true when PANE's row shows TEXT.
row_shows() {
	case $(list_row "$1") in *"$2"*) return 0 ;; esac
	return 1
}

# pane_shows PANE TEXT: true when PANE's screen shows TEXT.
pane_shows() {
	case $(tmux capture-pane -p -t "$1") in *"$2"*) return 0 ;; esac
	return 1
}

# selected: the pane on the selected row, the one drawn in reverse video.
selected() {
	tmux capture-pane -e -p -t "$LIST" | grep -F "$(printf '\033[7m')" |
		sed "s/$(printf '\033')\[[0-9;]*m//g" | awk '{ print $1; exit }'
}

# selected_is PANE: true when PANE's row is selected.
selected_is() {
	[ "$(selected)" = "$1" ]
}

# press KEY...: types KEYs into the list.
press() {
	tmux send-keys -t "$LIST" "$@"
}

# pane_gone PANE: true once PANE has closed.
pane_gone() {
	[ "$(tmux display-message -p -t "$1" '#{pane_id}' 2>/dev/null)" != "$1" ]
}

# client_pane CLIENT: the pane CLIENT views. Not `display-message -c`, whose
# #{pane_id} is its target pane's, not the client's.
client_pane() {
	tmux list-clients -F '#{client_name} #{pane_id}' | awk -v c="$1" '$1 == c { print $2 }'
}

# client_on CLIENT PANE: true when CLIENT views PANE.
client_on() {
	[ "$(client_pane "$1")" = "$2" ]
}

# client_session CLIENT: the session CLIENT is attached to.
client_session() {
	tmux list-clients -F '#{client_name} #{client_session}' | awk -v c="$1" '$1 == c { print $2 }'
}

# rows_of PANE: how many rows of the list show PANE.
rows_of() {
	list_screen | grep -cE "^ $1 "
}

# attach_second_viewer SESSION: attaches a second real client, beside
# attach_viewer's, to SESSION.
attach_second_viewer() {
	tmux -L "$VIEWER_SERVER" new-session -d -s v2 -x 120 -y 10 \
		"env -u TMUX tmux -u -S '$TEST_SOCKET' attach-session -t '$1'"
	wait_for "the second viewer to attach" clients_attached 2
}

# viewer_client VIEWER: the name of the client in viewer session VIEWER (v
# or v2), which is its terminal.
viewer_client() {
	tmux -L "$VIEWER_SERVER" display-message -p -t "$1" '#{pane_tty}'
}

# screen_shows VIEWER TEXT: true when the client in VIEWER shows TEXT.
screen_shows() {
	case $(tmux -u -L "$VIEWER_SERVER" capture-pane -p -t "$1") in *"$2"*) return 0 ;; esac
	return 1
}

# screen_lacks VIEWER TEXT: true when it doesn't.
screen_lacks() {
	if screen_shows "$1" "$2"; then
		return 1
	fi
}

# popup_row PANE: the line of the popup on the viewer v that shows PANE.
popup_row() {
	tmux -u -L "$VIEWER_SERVER" capture-pane -p -t v | grep -F "│ $1 "
}

# approval_shows PANE: true when PANE's row in the popup shows needs-approval
# whole, and after it the ● of a window you haven't seen.
approval_shows() {
	case $(popup_row "$1") in *"needs-approval"*"●"*) return 0 ;; esac
	return 1
}

# type_in VIEWER KEY...: types KEYs into the client in VIEWER.
type_in() {
	local v=$1
	shift
	tmux -L "$VIEWER_SERVER" send-keys -t "$v" "$@"
}

@test "panes prints the rows when its output is no terminal" {
	p=$(new_window w1)
	q=$(new_window w2)
	pstate "$p" claude needs-input --wait 'Bash permission'
	pstate "$q" pi running
	phangman "$q" wait K7QX
	run "$PIGEON" panes
	[ "$status" -eq 0 ]
	[ "${#lines[@]}" -eq 2 ]
	[[ ${lines[0]} == "$p "*"s:1"*"w1"*"claude"*"needs-input"*"Bash permission (attention)" ]]
	[[ ${lines[1]} == "$q "*"s:2"*"w2"*"pi"*"needs-approval"*"hangman K7QX (attention)" ]]
}

@test "panes says so when no pane has an agent state" {
	run "$PIGEON" panes
	[ "$status" -eq 0 ]
	[ "$output" = "(no pane has an agent state)" ]
}

@test "panes: a wait set by hand with a newline stays on its row" {
	p=$(new_window w1)
	q=$(new_window w2)
	pstate "$p" claude needs-input --wait x
	pstate "$q" pi done
	tmux set-option -p -t "$p" @pigeon-wait "$(printf 'first\nsecond')"
	run "$PIGEON" panes
	[ "$status" -eq 0 ]
	[ "${#lines[@]}" -eq 2 ]
	[[ ${lines[0]} == "$p "*"needs-input"*"first second (attention)" ]]
	[[ ${lines[1]} == "$q "*"done"* ]]
}

@test "panes: a pane whose only hangman client has died is not listed" {
	p=$(new_window w1)
	# A client that has exited. It exits on its own: a kill sent right after
	# the & can be lost, because bats's EXIT trap makes the test's shell
	# catch SIGTERM, and the child keeps that handler until it execs.
	(exit 0) &
	dead=$!
	wait "$dead"
	tmux set-option -p -t "$p" @pigeon-hold " $dead-DEAD"
	run "$PIGEON" panes
	[ "$output" = "(no pane has an agent state)" ]
}

@test "panes lists a pane once, though its window is in more than one session" {
	p=$(new_window w1)
	pstate "$p" claude done
	# s2 shares s's windows (a session group), and t has w1 linked in.
	tmux new-session -d -t s -s s2
	tmux new-session -d -s t -n t0 -c "$PANE_DIR" "$PANE_CMD"
	tmux link-window -d -s s:1 -t t:5
	[ "$(tmux list-panes -a -F '#{pane_id}' | grep -cx "$p")" -eq 3 ]
	run "$PIGEON" panes
	[ "$status" -eq 0 ]
	[ "${#lines[@]}" -eq 1 ]
	# With no client, the first session tmux lists.
	[[ ${lines[0]} == "$p "*"s:1 "*"w1"*"claude"*"done"* ]]
}

@test "panes --client, printed, names that client's session for a pane in its group" {
	p=$(new_window w1)
	pstate "$p" claude done
	tmux new-session -d -t s -s s2
	attach_viewer s2
	run "$PIGEON" panes --client "$(viewer_client v)"
	[ "$status" -eq 0 ]
	[ "${#lines[@]}" -eq 1 ]
	[[ ${lines[0]} == "$p "*"s2:1 "*"w1"* ]]
}

@test "panes with an unknown argument exits 2 with its usage" {
	run "$PIGEON" panes --bogus
	[ "$status" -eq 2 ]
	[[ $output == *"unknown argument: --bogus"*"usage: pigeon panes"* ]]
	run "$PIGEON" panes --client
	[ "$status" -eq 2 ]
	[[ $output == *"--client needs a client name"* ]]
}

@test "the list starts on the pane that most needs you" {
	a=$(new_window w1)
	b=$(new_window w2)
	c=$(new_window w3)
	pstate "$a" claude running
	pstate "$b" claude done
	pstate "$c" pi needs-input --wait x
	open_list
	[[ $(list_screen) == *"PANE"*"WHERE"*"WINDOW"*"AGENT"*"STATE"* ]]
	wait_for "the needs-input pane selected" selected_is "$c"
	# Then needs-approval, over done.
	press q
	wait_for "the list to end" pane_gone "$LIST"
	pstate "$c" pi running
	phangman "$a" wait K7QX
	open_list
	wait_for "the held pane selected" selected_is "$a"
}

@test "the list starts on one you haven't seen, among panes in the same state" {
	a=$(new_window w1)
	b=$(new_window w2)
	pstate "$a" claude done
	pstate "$b" claude done
	# You have seen a's window, not b's.
	tmux set-option -wu -t "$(window_of "$a")" @pigeon-attn
	open_list
	wait_for "the unseen pane selected" selected_is "$b"
	[[ $(list_row "$b") == *"done"*"●"* ]]
	[[ $(list_row "$a") != *"●"* ]]
}

@test "j and k, and the arrows, move the selection, and stop at either end" {
	a=$(new_window w1)
	b=$(new_window w2)
	c=$(new_window w3)
	pstate "$a" claude needs-input --wait x
	pstate "$b" claude running
	pstate "$c" claude running
	open_list
	wait_for "a selected" selected_is "$a"
	press j
	wait_for "b selected" selected_is "$b"
	press Down
	wait_for "c selected" selected_is "$c"
	# At the bottom, j stays; then k goes up one.
	press j k
	wait_for "b selected again" selected_is "$b"
	press Up
	wait_for "a selected again" selected_is "$a"
	# At the top, k stays; then j goes down one.
	press k j
	wait_for "b selected at last" selected_is "$b"
}

@test "Enter moves the client to the selected pane, in another session, and ends the list" {
	attach_viewer
	tmux new-session -d -s t -n t0 -c "$PANE_DIR" "$PANE_CMD"
	p=$(tmux display-message -p -t t:0 '#{pane_id}')
	pstate "$p" claude done
	[ "$(opt t:0 @pigeon-attn)" = 1 ]
	c=$(viewer_client v)
	open_list
	wait_for "$p selected" selected_is "$p"
	press Enter
	wait_for "the client on $p" client_on "$c" "$p"
	wait_for "the list to end" pane_gone "$LIST"
	# The visit hooks clear the window's attention, as for any visit.
	[ "$(opt t:0 @pigeon-attn)" = "" ]
}

@test "--client names the client that Enter moves" {
	# Client 1 views session s, where the list runs; client 2 views t. With
	# no --client, tmux would pick client 1, which views the list's session.
	# The pane is in a third session: clients of one session share its
	# current window, so a move within s would move client 1 too.
	attach_viewer
	tmux new-session -d -s t -n t0 -c "$PANE_DIR" "$PANE_CMD"
	attach_second_viewer t
	c1=$(viewer_client v)
	c2=$(viewer_client v2)
	tmux new-session -d -s u -n u0 -c "$PANE_DIR" "$PANE_CMD"
	p=$(tmux display-message -p -t u:0 '#{pane_id}')
	pstate "$p" claude needs-input --wait x
	open_list --client "$c2"
	wait_for "$p selected" selected_is "$p"
	press Enter
	wait_for "client 2 on $p" client_on "$c2" "$p"
	[ "$(client_pane "$c1")" = %0 ]
}

@test "in a session group, a pane's one row names the client's session, and Enter keeps the client there" {
	# Client 1 views s; client 2 views s2, which shares s's windows. The
	# sessions of a group keep their own current window, so a client that
	# Enter moved into s would move client 1 too.
	attach_viewer
	tmux new-session -d -t s -s s2
	attach_second_viewer s2
	c1=$(viewer_client v)
	c2=$(viewer_client v2)
	p=$(new_window w1)
	pstate "$p" claude needs-input --wait x
	# Client 1 has the latest input, so for the pane id alone tmux takes s,
	# the session with the latest activity.
	type_in v x
	wait_for "client 1's input" pane_shows %0 x
	open_list --client "$c2"
	wait_for "$p selected" selected_is "$p"
	[ "$(rows_of "$p")" -eq 1 ]
	row_shows "$p" "s2:1"
	press Enter
	wait_for "client 2 on $p" client_on "$c2" "$p"
	[ "$(client_session "$c2")" = s2 ]
	[ "$(client_pane "$c1")" = %0 ]
}

@test "without --client, the rows name the session of the client tmux picks" {
	# The only client views s2, of the group s and s2, and the list runs in
	# a window of both. The first session listed is s.
	tmux new-session -d -t s -s s2
	attach_viewer s2
	c=$(viewer_client v)
	p=$(new_window w1)
	pstate "$p" claude done
	open_list
	wait_for "$p selected" selected_is "$p"
	[ "$(rows_of "$p")" -eq 1 ]
	row_shows "$p" "s2:1"
	press Enter
	wait_for "the client on $p" client_on "$c" "$p"
	[ "$(client_session "$c")" = s2 ]
}

@test "q and Esc end the list and give the terminal back" {
	for key in q Escape; do
		out=$BATS_TEST_TMPDIR/stty-$key
		# The list runs from a shell, which records the terminal after it.
		# shellcheck disable=SC2016 # $0 and $1 are that shell's
		start_list tmux new-window -d -P -F '#{pane_id}' -t s -n "list-$key" \
			sh -c '"$0" panes; stty -a >"$1"; exec sleep 100000' "$PIGEON" "$out"
		[ "$(opt "$LIST" alternate_on)" = 1 ]
		press "$key"
		wait_for "the list to end" test -s "$out"
		flags=" $(tr '\n;' '  ' <"$out") "
		[[ $flags == *" echo "* ]]
		[[ $flags == *" icanon "* ]]
		[ "$(opt "$LIST" alternate_on)" = 0 ]
		[ "$(opt "$LIST" cursor_flag)" = 1 ]
	done
}

@test "a change while the list is open shows at the next read, and the selection keeps its pane" {
	b=$(new_window w1)
	pstate "$b" claude needs-input --wait x
	open_list
	wait_for "b selected" selected_is "$b"
	# A new pane that needs you more, listed before b: its session sorts first.
	tmux new-session -d -s a -n a0 -c "$PANE_DIR" "$PANE_CMD"
	a=$(tmux display-message -p -t a:0 '#{pane_id}')
	pstate "$a" pi needs-input --wait y
	pstate "$b" claude done
	wait_for "a's row" list_shows "a:0"
	wait_for "b done" row_shows "$b" done
	[ "$(selected)" = "$b" ]
	[ "$(list_screen | grep -nE "^ ($a|$b) " | cut -d: -f1 | tr '\n' ' ')" = "2 3 " ]
}

@test "the list scrolls to keep the selection in view" {
	n=0
	ids=""
	while [ "$n" -lt 5 ]; do
		p=$(new_window "w$n")
		pstate "$p" claude running
		ids="$ids $p"
		n=$((n + 1))
	done
	# shellcheck disable=SC2086 # split the pane ids into $1 to $5
	set -- $ids
	# Six lines: the header, three rows, a blank line and the footer.
	start_list tmux split-window -d -P -F '#{pane_id}' -t s:0 -l 6 "$PIGEON" panes
	wait_for "the first row selected" selected_is "$1"
	[ -z "$(list_row "$5")" ]
	press j j j j
	wait_for "the last row selected" selected_is "$5"
	[ -n "$(list_row "$5")" ]
	[ -z "$(list_row "$1")" ]
	[ -z "$(list_row "$2")" ]
}

@test "a resize shows at the next frame, and doesn't end the list" {
	n=0
	ids=""
	while [ "$n" -lt 5 ]; do
		p=$(new_window "w$n")
		pstate "$p" claude running
		ids="$ids $p"
		n=$((n + 1))
	done
	# shellcheck disable=SC2086 # split the pane ids into $1 to $5
	set -- $ids
	start_list tmux split-window -d -P -F '#{pane_id}' -t s:0 -l 6 "$PIGEON" panes
	[ -z "$(list_row "$4")" ]
	# A resize sends SIGWINCH, which must not end the read the list waits in.
	tmux resize-pane -t "$LIST" -y 10
	wait_for "the fifth row" row_listed "$5"
	row_listed "$1"
	[ "$(opt "$LIST" pane_dead)" = 0 ]
}

@test "each state shows in its style, including one you set" {
	tmux set-option -g @pigeon-done-style 'bg=colour88,fg=#ffcc00,bold'
	a=$(new_window w1)
	b=$(new_window w2)
	c=$(new_window w3)
	d=$(new_window w4)
	pstate "$a" claude needs-input --wait x
	pstate "$b" claude done
	pstate "$c" claude running
	phangman "$c" wait K7QX
	pstate "$d" claude running
	open_list
	drawn=$(tmux capture-pane -e -p -t "$LIST")
	esc=$(printf '\033')
	[[ $drawn == *"${esc}[30m${esc}[43m needs-input "* ]]
	[[ $drawn == *"${esc}[30m${esc}[45m needs-approval "* ]]
	[[ $drawn == *"${esc}[1m${esc}[38;2;255;204;0m${esc}[48;5;88m done "* ]]
	# Running has no tab color; the list draws it in @pigeon-running-style.
	[[ $drawn == *"${esc}[30m${esc}[42m running "* ]]
}

@test "<prefix> P opens the list in a popup on the client that pressed it, and Enter moves that client" {
	attach_viewer
	attach_second_viewer s
	c1=$(viewer_client v)
	c2=$(viewer_client v2)
	tmux new-session -d -s t -n t0 -c "$PANE_DIR" "$PANE_CMD"
	p=$(tmux display-message -p -t t:0 '#{pane_id}')
	pstate "$p" claude needs-input --wait x
	type_in v2 C-b P
	wait_for "the popup on client 2" screen_shows v2 "$FOOTER"
	screen_lacks v "$FOOTER"
	# The list in it moves that client, named (premise V10).
	pgrep -f -- "panes --client $c2" >/dev/null
	type_in v2 Enter
	wait_for "client 2 on $p" client_on "$c2" "$p"
	wait_for "the popup to close" screen_lacks v2 "$FOOTER"
	[ "$(client_pane "$c1")" = %0 ]
}

@test "--popup opens on the client it names, not the one with the latest input" {
	attach_viewer
	attach_second_viewer s
	c1=$(viewer_client v)
	pstate %0 claude done
	# Client 2 has the latest input: what it types reaches the pane it views.
	type_in v2 x
	wait_for "client 2's input" pane_shows %0 x
	# It waits until the popup closes. Not on bats's fd 3, which would hold
	# bats open.
	"$PIGEON" panes --popup "$c1" 3>&- &
	opener=$!
	wait_for "the popup on client 1" screen_shows v "$FOOTER"
	screen_lacks v2 "$FOOTER"
	type_in v q
	wait_for "the popup to close" screen_lacks v "$FOOTER"
	wait "$opener"
}

@test "the popup fits its rows, and is never larger than the client" {
	attach_viewer
	p=$(new_window w1)
	pstate "$p" claude needs-input --wait x
	viewer_press C-b P
	wait_for "the popup" screen_shows v "$FOOTER"
	screen=$(tmux -u -L "$VIEWER_SERVER" capture-pane -p -t v)
	# Inside the border: the header, one row, a blank line and the footer.
	[ "$(printf '%s\n' "$screen" | grep -c '│')" -eq 4 ]
	# Narrower than the client, so centered.
	[[ $(printf '%s\n' "$screen" | grep '┌') == ' '*'┌'* ]]
	viewer_press q
	wait_for "the popup to close" screen_lacks v "$FOOTER"
	# Rows that need more than the client's 120 x 10 still get a popup: ten
	# rows, and waits of 93 characters, which the 49 before them push to a
	# popup 145 wide.
	wait=$(printf 'a wait long enough that the columns before it push the line past the width of the client %04d' 0)
	[ "${#wait}" -eq 93 ]
	n=0
	while [ "$n" -lt 9 ]; do
		q=$(new_window "w$n")
		pstate "$q" claude needs-input --wait "$wait"
		n=$((n + 1))
	done
	viewer_press C-b P
	wait_for "the capped popup" screen_shows v "$FOOTER"
}

@test "a pane that needs approval only after the popup opens still fits in it" {
	attach_viewer
	# A window name long enough that a popup sized for running cuts the
	# state itself, not only the ● after it.
	p=$(new_window api-backlog)
	pstate "$p" claude running
	viewer_press C-b P
	wait_for "the popup" screen_shows v "$FOOTER"
	[[ $(popup_row "$p") == *"running"* ]]
	# A popup can't grow: it opened wide enough for the widest state.
	phangman "$p" wait K7QX
	wait_for "$p's row to show needs-approval whole, then its ●" approval_shows "$p"
}
