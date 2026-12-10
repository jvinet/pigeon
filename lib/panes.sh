# shellcheck shell=bash
# `pigeon panes`: the panes with an agent state or a hangman request, as a
# list to pick one from. Enter moves the client to the selected pane.
# pigeon.tmux binds <prefix> P to open it in a popup, and `pigeon status`
# prints the same rows. Needs state.sh (pigeon_live_holds).

# Seconds between reads while the list is open. A whole number: bash 3.2's
# `read -t` takes no fraction.
PIGEON_PANES_REFRESH=2

# pigeon_panes_read [CLIENT]: reads the panes that have an agent state or
# hold a hangman request, in tmux's order, into PIGEON_PANE_COUNT and these
# arrays:
#
#   PIGEON_PANE_ID      %N
#   PIGEON_PANE_WHERE   session:index
#   PIGEON_PANE_TARGET  $S:@W.%N, the session, window and pane of WHERE
#   PIGEON_PANE_WINDOW  the window's name
#   PIGEON_PANE_AGENT   claude, pi, ...
#   PIGEON_PANE_STATE   running, needs-input or done; needs-approval while it
#                       holds a request, unless it needs input, as in the tab
#   PIGEON_PANE_WAIT    what it waits on, the error it stopped on, or
#                       "hangman CODES"
#   PIGEON_PANE_ATTN    1 when its window has attention
#
# Each pane is read once. tmux lists a pane once for each session that has
# its window: every session of a group (new-session -t), which share their
# windows, and each session a window is linked into. Its row is the one in
# CLIENT's session, when that session has the window, and otherwise the
# first that tmux lists.
#
# One tmux call, whatever the number of panes: three list-panes, each with
# its one free-text field last on the line, because session and window names
# may hold the '|' that separates the rest. One list-panes with a format of
# three lines would do, but tmux 3.5a prints a newline in a format as '_'.
# With CLIENT, a list-clients comes first, for CLIENT's session.
# Returns 1 when tmux doesn't answer or the three lists disagree.
pigeon_panes_read() {
	local client=${1-} own="" filter='#{||:#{@pigeon-state},#{@pigeon-hold}}' out line id tag
	local n=0 s=0 w=0 k c=0 j pn codes entry state wait
	local -a cmd=() ids states agents attns holds waits sids wids wheres windows keep
	PIGEON_PANE_COUNT=0
	PIGEON_PANE_ID=() PIGEON_PANE_WHERE=() PIGEON_PANE_TARGET=() PIGEON_PANE_WINDOW=()
	PIGEON_PANE_AGENT=() PIGEON_PANE_STATE=() PIGEON_PANE_WAIT=() PIGEON_PANE_ATTN=()
	# list-clients gives each client's own session. display-message -c
	# CLIENT -p doesn't: on tmux 3.8 it expanded #{session_id}, and even
	# #{client_session}, for the client with the latest input, and for a
	# client that had gone it named another (2026-12-10).
	[ -z "$client" ] || cmd=(list-clients -F 'c|#{session_id}|#{client_name}' \;)
	# -u: a person may run this outside tmux, where with no UTF-8 locale tmux
	# prints each non-ASCII character as '_'.
	out=$(tmux -u ${cmd[@]+"${cmd[@]}"} list-panes -a -f "$filter" \
		-F '#{pane_id}|a|#{@pigeon-state}|#{@pigeon-agent}|#{@pigeon-attn}|#{@pigeon-hold}|#{@pigeon-wait}' \; \
		list-panes -a -f "$filter" -F '#{pane_id}|s|#{session_id}|#{window_id}|#{session_name}:#{window_index}' \; \
		list-panes -a -f "$filter" -F '#{pane_id}|w|#{window_name}' 2>/dev/null) || return 1
	while IFS= read -r line; do
		case $line in
		%[0-9]*'|'[asw]'|'*) ;;
		*)
			if [ "$n" -eq 0 ]; then
				# Before the first pane, list-clients' lines.
				case $line in
				'c|'*)
					line=${line#c|}
					[ "${line#*|}" != "$client" ] || own=${line%%|*}
					;;
				esac
			elif [ "$s" -eq 0 ]; then
				# A wait set by hand can hold a newline, which Pigeon's
				# own writes never do. Its rest goes back on its row.
				waits[n - 1]="${waits[n - 1]} $line"
			fi
			continue
			;;
		esac
		id=${line%%|*}
		line=${line#*|}
		tag=${line%%|*}
		line=${line#*|}
		case $tag in
		a)
			pigeon_fields "$line" 5
			ids[n]=$id
			states[n]=${PIGEON_FIELDS[0]}
			agents[n]=${PIGEON_FIELDS[1]}
			attns[n]=${PIGEON_FIELDS[2]}
			holds[n]=${PIGEON_FIELDS[3]}
			waits[n]=${PIGEON_FIELDS[4]}
			n=$((n + 1))
			;;
		s)
			[ "${ids[s]-}" = "$id" ] || return 1
			pigeon_fields "$line" 3
			sids[s]=${PIGEON_FIELDS[0]}
			wids[s]=${PIGEON_FIELDS[1]}
			wheres[s]=${PIGEON_FIELDS[2]}
			s=$((s + 1))
			;;
		w)
			[ "${ids[w]-}" = "$id" ] || return 1
			windows[w]=$line
			w=$((w + 1))
			;;
		esac
	done <<EOF
$out
EOF
	[ "$s" -eq "$n" ] && [ "$w" -eq "$n" ] || return 1
	# keep[N]: the line kept for pane %N.
	k=0
	while [ "$k" -lt "$n" ]; do
		pn=${ids[k]#%}
		j=${keep[pn]-}
		if [ -z "$j" ] || { [ "${sids[k]}" = "$own" ] && [ "${sids[j]}" != "$own" ]; }; then
			keep[pn]=$k
		fi
		k=$((k + 1))
	done
	k=0
	while [ "$k" -lt "$n" ]; do
		if [ "${keep[${ids[k]#%}]}" != "$k" ]; then
			k=$((k + 1))
			continue
		fi
		codes=""
		pigeon_live_holds "${holds[k]}"
		for entry in $REPLY; do
			codes="$codes${codes:+, }${entry#*-}"
		done
		state=${states[k]}
		wait=${waits[k]}
		# A pane whose only request's client has died holds nothing.
		if [ -n "$state" ] || [ -n "$codes" ]; then
			if [ -n "$codes" ] && [ "$state" != needs-input ]; then
				state=needs-approval
				wait="hangman $codes"
			fi
			PIGEON_PANE_ID[c]=${ids[k]}
			PIGEON_PANE_WHERE[c]=${wheres[k]}
			PIGEON_PANE_TARGET[c]=${sids[k]}:${wids[k]}.${ids[k]}
			pigeon_clean_text "${windows[k]}"
			PIGEON_PANE_WINDOW[c]=$REPLY
			PIGEON_PANE_AGENT[c]=${agents[k]}
			PIGEON_PANE_STATE[c]=$state
			pigeon_clean_text "$wait"
			PIGEON_PANE_WAIT[c]=$REPLY
			PIGEON_PANE_ATTN[c]=${attns[k]}
			c=$((c + 1))
		fi
		k=$((k + 1))
	done
	PIGEON_PANE_COUNT=$c
}

# pigeon_panes_print PREFIX: prints the rows pigeon_panes_read read, one line
# each, after PREFIX. `pigeon status` prints its panes section with this.
pigeon_panes_print() {
	local i=0 attn
	while [ "$i" -lt "$PIGEON_PANE_COUNT" ]; do
		attn=""
		[ "${PIGEON_PANE_ATTN[i]}" = 1 ] && attn=" (attention)"
		pigeon_clean_text "${PIGEON_PANE_WINDOW[i]}" 20
		printf '%s%-5s %-12s %-20s %-9s %-14s %s%s\n' "$1" "${PIGEON_PANE_ID[i]}" "${PIGEON_PANE_WHERE[i]}" \
			"$REPLY" "${PIGEON_PANE_AGENT[i]}" "${PIGEON_PANE_STATE[i]}" "${PIGEON_PANE_WAIT[i]}" "$attn"
		i=$((i + 1))
	done
	[ "$PIGEON_PANE_COUNT" -gt 0 ] || printf '%s(no pane has an agent state)\n' "$1"
}

PIGEON_PANES_USAGE='usage: pigeon panes [--client CLIENT | --popup CLIENT]'

# pigeon_panes_cmd ARGS: `pigeon panes`. On a terminal in tmux, the list to
# pick from; anywhere else, the rows, printed once.
#
#   --client CLIENT  the client that Enter moves; without it, tmux picks the
#                    one that views the pane the list runs in
#   --popup CLIENT   open the list in a popup on CLIENT (<prefix> P runs this)
pigeon_panes_cmd() {
	local client="" popup=""
	while [ $# -gt 0 ]; do
		case $1 in
		--client | --popup)
			if [ $# -lt 2 ] || [ -z "$2" ]; then
				printf 'pigeon panes: %s needs a client name\n%s\n' "$1" "$PIGEON_PANES_USAGE" >&2
				return 2
			fi
			case $1 in
			--client) client=$2 ;;
			--popup) popup=$2 ;;
			esac
			shift 2
			;;
		*)
			printf 'pigeon panes: unknown argument: %s\n%s\n' "$1" "$PIGEON_PANES_USAGE" >&2
			return 2
			;;
		esac
	done
	if [ -n "$popup" ]; then
		pigeon_panes_popup "$popup"
		return
	fi
	if [ -t 0 ] && [ -t 1 ] && { [ -n "$client" ] || [ -n "${TMUX:-}" ]; }; then
		pigeon_panes_ui "$client"
		return
	fi
	if ! pigeon_panes_read "$client"; then
		printf 'pigeon panes: no tmux server%s\n' "${TMUX:+ at ${TMUX%%,*}}" >&2
		return 1
	fi
	pigeon_panes_print ""
}

# pigeon_panes_popup CLIENT: opens the list in a popup on CLIENT, sized to
# fit the rows, but never larger than CLIENT, where tmux refuses a popup
# ("width too large"). Inside, the list runs with --client CLIENT: a command
# run in a popup can't tell which client shows it, and tmux resolves "the
# current client" to the one with the latest input (premise V10).
pigeon_panes_popup() {
	local client=$1 size cw ch w h root
	size=$(tmux display-message -c "$client" -p '#{client_width} #{client_height}' 2>/dev/null)
	cw=${size%% *}
	ch=${size##* }
	case $cw$ch in
	"" | *[!0-9]*)
		printf 'pigeon panes: no client %s\n' "$client" >&2
		return 1
		;;
	esac
	pigeon_panes_read "$client" || PIGEON_PANE_COUNT=0
	pigeon_panes_layout 0
	# The border takes two columns and two rows.
	w=$((PIGEON_PANES_WIDTH + 2))
	h=$((PIGEON_PANE_COUNT + 5))
	[ "$PIGEON_PANE_COUNT" -gt 0 ] || h=6
	[ "$w" -le "$cw" ] || w=$cw
	[ "$h" -le "$ch" ] || h=$ch
	root=$(cd "$PIGEON_ROOT" && pwd -P)
	# The program and its arguments go to tmux as separate words, so no shell
	# reads them: the default shell may be one that quotes differently.
	exec tmux display-popup -c "$client" -E -w "$w" -h "$h" -T ' pigeon ' \
		"$root/bin/pigeon" panes --client "$client"
}

# The list's state, shared by the functions below: the selected row and its
# pane, and the first row shown.
PIGEON_PANES_SEL=0
PIGEON_PANES_SEL_ID=""
PIGEON_PANES_TOP=0

# pigeon_panes_ui CLIENT: the list. It reads the rows every
# PIGEON_PANES_REFRESH seconds and draws them, the selection following its
# pane. Up and Down, or k and j, move; Enter moves CLIENT to the selected
# pane and ends; q or Esc ends. With no CLIENT, the client tmux picks when
# the list starts: the one that views the pane the list runs in.
pigeon_panes_ui() {
	local client=$1 key rest t0 read_at=-100 esc_wait=1
	# Named now, so the rows name its session (pigeon_panes_read).
	[ -n "$client" ] || client=$(tmux display-message -p '#{client_name}' 2>/dev/null)
	# bash 3.2 takes whole seconds, so there a lone Esc ends a second later.
	[ "${BASH_VERSINFO[0]}" -lt 4 ] || esc_wait=0.05
	PIGEON_PANES_TTY=$(stty -g 2>/dev/null)
	trap pigeon_panes_ui_end EXIT
	trap 'exit 0' INT TERM HUP
	# No echo between reads, the alternate screen, no cursor, and no line
	# wrap: a line too long for the terminal is clipped rather than wrapped.
	stty -echo -icanon min 1 time 0 2>/dev/null
	printf '\033[?1049h\033[?25l\033[?7l'
	pigeon_panes_styles
	while :; do
		if [ $((SECONDS - read_at)) -ge "$PIGEON_PANES_REFRESH" ]; then
			pigeon_panes_read "$client" || PIGEON_PANE_COUNT=0
			pigeon_panes_select
			read_at=$SECONDS
		fi
		pigeon_panes_draw
		t0=$SECONDS
		key=""
		if ! IFS= read -r -n 1 -d '' -t 1 key; then
			# bash 3.2 returns 1 for a timeout and for the end of input
			# alike, but only a timeout lasts the full second.
			[ "$SECONDS" -ne "$t0" ] || exit 0
			continue
		fi
		case $key in
		j) pigeon_panes_move 1 ;;
		k) pigeon_panes_move -1 ;;
		$'\n' | $'\r')
			if pigeon_panes_go "$client"; then
				exit 0
			fi
			# The pane went away: read again.
			read_at=-100
			;;
		q) exit 0 ;;
		$'\033')
			rest=""
			IFS= read -r -n 2 -d '' -t "$esc_wait" rest
			case $rest in
			'[A' | OA) pigeon_panes_move -1 ;;
			'[B' | OB) pigeon_panes_move 1 ;;
			"") exit 0 ;;
			esac
			;;
		esac
	done
}

# pigeon_panes_ui_end: puts the terminal back as the list found it.
pigeon_panes_ui_end() {
	printf '\033[?7h\033[?25h\033[?1049l'
	[ -z "${PIGEON_PANES_TTY:-}" ] || stty "$PIGEON_PANES_TTY" 2>/dev/null
}

# pigeon_panes_styles: reads the look options, so each state shows here in
# its tab's style, and running in @pigeon-running-style, which only the list
# uses: a running tab shows the marker, not a color.
pigeon_panes_styles() {
	local reply
	reply=$(tmux display-message -p \
		'#{@pigeon-needs-input-style}|#{@pigeon-needs-approval-style}|#{@pigeon-done-style}|#{@pigeon-running-style}' 2>/dev/null)
	pigeon_fields "$reply" 4
	pigeon_style_sgr "${PIGEON_FIELDS[0]}"
	PIGEON_PANES_SGR_INPUT=$REPLY
	pigeon_style_sgr "${PIGEON_FIELDS[1]}"
	PIGEON_PANES_SGR_APPROVAL=$REPLY
	pigeon_style_sgr "${PIGEON_FIELDS[2]}"
	PIGEON_PANES_SGR_DONE=$REPLY
	pigeon_style_sgr "${PIGEON_FIELDS[3]}"
	PIGEON_PANES_SGR_RUNNING=$REPLY
}

# pigeon_panes_select: after a read, selects the pane that was selected. If
# it is gone, the row where it was; at the first read, the pane that most
# needs you: needs-input, then needs-approval, then done, then running, and
# among those, one you haven't seen first.
pigeon_panes_select() {
	local i=0 n=$PIGEON_PANE_COUNT best=-1 rank best_rank=99
	if [ -n "$PIGEON_PANES_SEL_ID" ]; then
		while [ "$i" -lt "$n" ]; do
			if [ "${PIGEON_PANE_ID[i]}" = "$PIGEON_PANES_SEL_ID" ]; then
				PIGEON_PANES_SEL=$i
				return 0
			fi
			i=$((i + 1))
		done
		[ "$PIGEON_PANES_SEL" -lt "$n" ] || PIGEON_PANES_SEL=$((n - 1))
	else
		while [ "$i" -lt "$n" ]; do
			case ${PIGEON_PANE_STATE[i]} in
			needs-input) rank=0 ;;
			needs-approval) rank=2 ;;
			done) rank=4 ;;
			*) rank=6 ;;
			esac
			[ "${PIGEON_PANE_ATTN[i]}" = 1 ] || rank=$((rank + 1))
			if [ "$rank" -lt "$best_rank" ]; then
				best=$i
				best_rank=$rank
			fi
			i=$((i + 1))
		done
		PIGEON_PANES_SEL=$best
	fi
	[ "$PIGEON_PANES_SEL" -ge 0 ] || PIGEON_PANES_SEL=0
	PIGEON_PANES_SEL_ID=${PIGEON_PANE_ID[PIGEON_PANES_SEL]-}
}

# pigeon_panes_move N: moves the selection N rows, stopping at either end.
pigeon_panes_move() {
	local i=$((PIGEON_PANES_SEL + $1))
	[ "$i" -lt "$PIGEON_PANE_COUNT" ] || i=$((PIGEON_PANE_COUNT - 1))
	[ "$i" -ge 0 ] || i=0
	PIGEON_PANES_SEL=$i
	PIGEON_PANES_SEL_ID=${PIGEON_PANE_ID[i]-}
}

# pigeon_panes_go CLIENT: moves CLIENT to the selected pane: the session its
# row names, its window, and the pane. -Z keeps a zoomed window zoomed, as
# choose-tree does. The target names the session because a pane id alone
# names no session: for a pane in a session group, tmux takes the session
# with the latest activity, which can be another client's.
pigeon_panes_go() {
	local target=${PIGEON_PANE_TARGET[PIGEON_PANES_SEL]-}
	[ -n "$1" ] && [ -n "$target" ] || return 1
	tmux switch-client -c "$1" -Z -t "$target" 2>/dev/null
}

# pigeon_panes_fit TEXT WIDTH: sets REPLY to TEXT cut to WIDTH characters,
# its last one then '…', and padded with spaces to WIDTH.
pigeon_panes_fit() {
	local text=$1 width=$2 pad
	if [ "${#text}" -gt "$width" ]; then
		if [ "$width" -gt 0 ]; then
			text="${text:0:width-1}…"
		else
			text=""
		fi
	fi
	printf -v pad '%*s' $((width - ${#text})) ""
	REPLY=$text$pad
}

# pigeon_panes_layout COLUMNS: sizes the columns to the rows read. The last
# column, what a pane waits on, gets what is left of COLUMNS; with COLUMNS 0,
# all it needs. Sets PIGEON_PANES_WIDTH to the width of the widest line.
#
# The state column fits needs-approval, the widest state, even when no row
# shows it: a row's state changes while the list is open, and the popup the
# list opens in can't grow.
#
#   " ID  WHERE  WINDOW  AGENT  [ STATE ] ● WAIT "
pigeon_panes_layout() {
	local cols=$1 i=0 len fixed widest=needs-approval
	PIGEON_PANES_W_ID=4 PIGEON_PANES_W_WHERE=5 PIGEON_PANES_W_WINDOW=6
	PIGEON_PANES_W_AGENT=5 PIGEON_PANES_W_STATE=${#widest} PIGEON_PANES_W_WAIT=0
	while [ "$i" -lt "$PIGEON_PANE_COUNT" ]; do
		len=${#PIGEON_PANE_ID[i]}
		[ "$len" -le "$PIGEON_PANES_W_ID" ] || PIGEON_PANES_W_ID=$len
		len=${#PIGEON_PANE_WHERE[i]}
		[ "$len" -le "$PIGEON_PANES_W_WHERE" ] || PIGEON_PANES_W_WHERE=$len
		len=${#PIGEON_PANE_WINDOW[i]}
		[ "$len" -le "$PIGEON_PANES_W_WINDOW" ] || PIGEON_PANES_W_WINDOW=$len
		len=${#PIGEON_PANE_AGENT[i]}
		[ "$len" -le "$PIGEON_PANES_W_AGENT" ] || PIGEON_PANES_W_AGENT=$len
		len=${#PIGEON_PANE_STATE[i]}
		[ "$len" -le "$PIGEON_PANES_W_STATE" ] || PIGEON_PANES_W_STATE=$len
		len=${#PIGEON_PANE_WAIT[i]}
		[ "$len" -le "$PIGEON_PANES_W_WAIT" ] || PIGEON_PANES_W_WAIT=$len
		i=$((i + 1))
	done
	[ "$PIGEON_PANES_W_WINDOW" -le 24 ] || PIGEON_PANES_W_WINDOW=24
	# The margin, the columns and the gaps between them, up to the wait.
	fixed=$((1 + PIGEON_PANES_W_ID + 2 + PIGEON_PANES_W_WHERE + 2 + PIGEON_PANES_W_WINDOW + 2 + \
		PIGEON_PANES_W_AGENT + 2 + PIGEON_PANES_W_STATE + 2 + 3))
	PIGEON_PANES_WIDTH=$((fixed + PIGEON_PANES_W_WAIT + 1))
	[ "$PIGEON_PANES_WIDTH" -ge "${#PIGEON_PANES_FOOTER}" ] || PIGEON_PANES_WIDTH=${#PIGEON_PANES_FOOTER}
	if [ "$cols" -gt 0 ] && [ "$PIGEON_PANES_W_WAIT" -gt $((cols - fixed - 1)) ]; then
		PIGEON_PANES_W_WAIT=$((cols - fixed - 1))
		[ "$PIGEON_PANES_W_WAIT" -ge 0 ] || PIGEON_PANES_W_WAIT=0
	fi
}

PIGEON_PANES_FOOTER=' ↑↓ move · enter go · q close · ● not seen yet '

# pigeon_panes_draw: draws the list to fit the terminal, scrolled so the
# selection shows. It builds the whole frame and writes it at once, over
# the last one, so nothing flickers.
pigeon_panes_draw() {
	local size lines cols body top i frame n=$PIGEON_PANE_COUNT
	size=$(stty size 2>/dev/null)
	lines=${size%% *}
	cols=${size##* }
	case $lines in "" | *[!0-9]* | 0) lines=24 ;; esac
	case $cols in "" | *[!0-9]* | 0) cols=80 ;; esac
	pigeon_panes_layout "$cols"
	# The header, a blank line and the footer take three lines.
	body=$((lines - 3))
	[ "$body" -ge 1 ] || body=1
	top=$PIGEON_PANES_TOP
	[ "$PIGEON_PANES_SEL" -ge "$top" ] || top=$PIGEON_PANES_SEL
	[ "$PIGEON_PANES_SEL" -lt $((top + body)) ] || top=$((PIGEON_PANES_SEL - body + 1))
	[ "$top" -le $((n - body)) ] || top=$((n - body))
	[ "$top" -ge 0 ] || top=0
	PIGEON_PANES_TOP=$top
	pigeon_panes_fit PANE "$PIGEON_PANES_W_ID"
	frame=$'\033[H\033[2m '"$REPLY  "
	pigeon_panes_fit WHERE "$PIGEON_PANES_W_WHERE"
	frame="$frame$REPLY  "
	pigeon_panes_fit WINDOW "$PIGEON_PANES_W_WINDOW"
	frame="$frame$REPLY  "
	pigeon_panes_fit AGENT "$PIGEON_PANES_W_AGENT"
	frame="$frame$REPLY   STATE"$'\033[0m\033[K\n'
	i=$top
	while [ "$i" -lt "$n" ] && [ "$i" -lt $((top + body)) ]; do
		pigeon_panes_row "$i" "$cols"
		frame="$frame$REPLY"$'\033[K\n'
		i=$((i + 1))
	done
	[ "$n" -gt 0 ] || frame="$frame (no pane has an agent state)"$'\033[K\n'
	frame="$frame"$'\033[K\n\033[2m'"$PIGEON_PANES_FOOTER"$'\033[0m\033[K\033[J'
	printf '%s' "$frame"
}

# pigeon_panes_row I COLUMNS: sets REPLY to row I, laid out in the columns
# pigeon_panes_layout sized. The state shows in its style from the look
# options. The selected row is drawn in reverse video, across the whole line.
pigeon_panes_row() {
	local i=$1 cols=$2 on="" off="" left state sgr="" mark="  " right used pad
	if [ "$i" -eq "$PIGEON_PANES_SEL" ]; then
		on=$'\033[7m'
		off=$'\033[0m'
	fi
	pigeon_panes_fit "${PIGEON_PANE_ID[i]}" "$PIGEON_PANES_W_ID"
	left=" $REPLY  "
	pigeon_panes_fit "${PIGEON_PANE_WHERE[i]}" "$PIGEON_PANES_W_WHERE"
	left="$left$REPLY  "
	pigeon_panes_fit "${PIGEON_PANE_WINDOW[i]}" "$PIGEON_PANES_W_WINDOW"
	left="$left$REPLY  "
	pigeon_panes_fit "${PIGEON_PANE_AGENT[i]}" "$PIGEON_PANES_W_AGENT"
	left="$left$REPLY  "
	state=${PIGEON_PANE_STATE[i]}
	case $state in
	needs-input) sgr=$PIGEON_PANES_SGR_INPUT ;;
	needs-approval) sgr=$PIGEON_PANES_SGR_APPROVAL ;;
	done) sgr=$PIGEON_PANES_SGR_DONE ;;
	running) sgr=$PIGEON_PANES_SGR_RUNNING ;;
	esac
	pigeon_panes_fit "$state" "$PIGEON_PANES_W_STATE"
	state=" $REPLY "
	[ "${PIGEON_PANE_ATTN[i]}" != 1 ] || mark="● "
	pigeon_panes_fit "${PIGEON_PANE_WAIT[i]}" "$PIGEON_PANES_W_WAIT"
	right=" $mark$REPLY"
	# Pad the selected row to the edge, so its bar spans the line.
	used=$((${#left} + ${#state} + ${#right}))
	if [ -n "$on" ] && [ "$used" -lt "$cols" ]; then
		printf -v pad '%*s' $((cols - used)) ""
		right=$right$pad
	fi
	if [ -n "$sgr" ]; then
		REPLY="$on$left"$'\033[0m'"$sgr$state"$'\033[0m'"$on$right$off"
	else
		REPLY="$on$left$state$right$off"
	fi
}

# pigeon_style_sgr STYLE: sets REPLY to the escape sequence that draws a
# tmux style, such as bg=yellow,fg=black, in a terminal. It knows the
# colors and attributes a tab style is likely to use: black to white,
# bright*, theme* (as the color it is named after), colourN, #rrggbb and
# default; bold, dim, italics, underscore, blink and reverse. It ignores the
# rest, so an unknown color shows as the terminal's own.
pigeon_style_sgr() {
	local rest=$1 item base val codes="" n
	while [ -n "$rest" ]; do
		item=${rest%%[, ]*}
		case $rest in
		*[,\ ]*) rest=${rest#*[, ]} ;;
		*) rest="" ;;
		esac
		n=""
		case $item in
		fg=*) base=30 ;;
		bg=*) base=40 ;;
		bold) n=1 ;;
		dim) n=2 ;;
		italics) n=3 ;;
		underscore) n=4 ;;
		blink) n=5 ;;
		reverse) n=7 ;;
		*) continue ;;
		esac
		if [ -n "$n" ]; then
			codes="$codes;$n"
			continue
		fi
		val=${item#*=}
		val=${val#theme}
		case $val in
		bright*)
			base=$((base + 60))
			val=${val#bright}
			;;
		lightgrey) val=white ;;
		darkgrey)
			base=$((base + 60))
			val=black
			;;
		esac
		case $val in
		black) n=0 ;;
		red) n=1 ;;
		green) n=2 ;;
		yellow) n=3 ;;
		blue) n=4 ;;
		magenta) n=5 ;;
		cyan) n=6 ;;
		white) n=7 ;;
		default | terminal) n=9 ;;
		colour[0-9]* | color[0-9]*)
			n=${val#colo*r}
			case $n in *[!0-9]*) continue ;; esac
			[ "$n" -le 255 ] || continue
			codes="$codes;$((base + 8));5;$((10#$n))"
			continue
			;;
		'#'[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F])
			codes="$codes;$((base + 8));2;$((16#${val:1:2}));$((16#${val:3:2}));$((16#${val:5:2}))"
			continue
			;;
		*) continue ;;
		esac
		codes="$codes;$((base + n))"
	done
	REPLY=""
	[ -z "$codes" ] || REPLY=$'\033['"${codes#;}m"
}
