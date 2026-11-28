# shellcheck shell=bash
# Pane state: `pigeon state` and `pigeon reset`.
#
# A pane's state lives in its own tmux options, so it needs no files and
# disappears with the pane:
#
#   @pigeon-state  (pane)    running, needs-input or done; unset means off
#   @pigeon-agent  (pane)    claude, pi, opencode, ...
#   @pigeon-wait   (pane)    what a needs-input waits on, or the error a done
#                            stopped on
#   @pigeon-seq    (pane)    bumped on every transition; a delayed push checks it
#   @pigeon-attn   (window)  1 once a needs-input, needs-approval or done
#                            arrived while no client was viewing the window;
#                            pigeon.tmux's visit hooks unset it
#   @pigeon-bg     (pane)    Bash calls Claude Code moved to the background
#                            (lib/hooks/claude.sh)
#   @pigeon-hold   (pane)    the hangman requests that wait on the operator, as
#                            " PID-CODE" entries (lib/hooks/hangman.sh)
#   @pigeon-hold-seq (pane)  bumped on each request held; a delayed push checks it
#   @pigeon-tap    (pane)    the pid of the hax whose output the pane's pipe
#                            feeds to Pigeon's tap (lib/hooks/hax.sh)

PIGEON_STATE_USAGE='usage: pigeon state <agent> <running|needs-input|done|off> [--wait TEXT] [--error TYPE] [--pid PID]'

# pigeon_state_cmd ARGS: `pigeon state`. It runs in event mode, so a usage
# error is logged, shown only when stderr is a terminal, and still exits 0.
#
# --pid names the agent's process. A harness shim passes it so that a child
# agent the pane's agent started, which inherits TMUX_PANE but doesn't own
# the pane's terminal, changes nothing (see pigeon_owns_terminal).
pigeon_state_cmd() {
	local agent=${1-} state=${2-} wait="" error="" pid="" text=""
	if [ $# -lt 2 ]; then
		pigeon_complain "pigeon state: an agent and a state are required. $PIGEON_STATE_USAGE"
		return 0
	fi
	shift 2
	while [ $# -gt 0 ]; do
		case $1 in
		--wait | --error | --pid)
			if [ $# -lt 2 ]; then
				pigeon_complain "pigeon state: $1 needs a value"
				return 0
			fi
			case $1 in
			--wait) wait=$2 ;;
			--error) error=$2 ;;
			--pid)
				case $2 in
				"" | *[!0-9]*)
					pigeon_complain "pigeon state: --pid takes a process id, not '$2'"
					return 0
					;;
				esac
				pid=$2
				;;
			esac
			shift 2
			;;
		*)
			pigeon_complain "pigeon state: unknown argument: $1. $PIGEON_STATE_USAGE"
			return 0
			;;
		esac
	done
	case $agent in
	"" | *[!A-Za-z0-9._-]*)
		pigeon_complain "pigeon state: an agent name is letters, digits, '.', '_' and '-': $agent"
		return 0
		;;
	esac
	case $state in
	needs-input) text=$wait ;;
	done) text=$error ;;
	running | off) ;;
	*)
		pigeon_complain "pigeon state: unknown state: $state. $PIGEON_STATE_USAGE"
		return 0
		;;
	esac
	pigeon_clean_text "$text"
	pigeon_transition "$agent" "$state" "$REPLY" "" "" "$pid"
}

# pigeon_transition AGENT STATE TEXT [FROM] [KEEP] [PID]: moves the pane that
# $TMUX_PANE names to STATE. TEXT is what a needs-input waits on, or the error
# a done stopped on. An event that repeats the pane's state, agent and text is
# not a transition, and changes nothing, and so is a done while the pane holds
# a hangman request whose client still runs.
#
#   FROM  states the pane must be in now, space-separated; otherwise nothing
#         changes (Claude's idle_prompt clears only a stale running or
#         needs-input)
#   KEEP  when set and the pane is already in STATE, keep its text (Claude's
#         permission_prompt fallback carries no tool name)
#   PID   the agent's process. The event counts only if that process owns the
#         pane's terminal as its foreground group, so a child agent the pane's
#         agent started, which inherits TMUX_PANE, changes nothing (V2)
pigeon_transition() {
	local agent=$1 state=$2 text=$3 from=${4-} keep=${5-} pid=${6-}
	local pane reply window tty cur_state cur_agent cur_text hold p
	local -a cmd
	pigeon_in_tmux || return 0
	pane=$TMUX_PANE
	# No -u needed: tmux treats a client with TMUX set as UTF-8 whatever the
	# locale (3.5a and 3.8), so a non-ASCII wait reads back as written.
	reply=$(tmux display-message -p -t "$pane" \
		'#{pane_id}|#{window_id}|#{pane_tty}|#{@pigeon-state}|#{@pigeon-agent}|#{@pigeon-hold}|#{@pigeon-wait}' 2>/dev/null)
	pigeon_fields "$reply" 7
	# display-message succeeds even for a pane that doesn't exist, and expands
	# the format with no pane (tmux 3.8), so the pane must name itself.
	if [ "${PIGEON_FIELDS[0]}" != "$pane" ]; then
		pigeon_debug "$agent $state: pane $pane does not exist; nothing to do"
		return 0
	fi
	window=${PIGEON_FIELDS[1]}
	tty=${PIGEON_FIELDS[2]}
	cur_state=${PIGEON_FIELDS[3]}
	cur_agent=${PIGEON_FIELDS[4]}
	hold=${PIGEON_FIELDS[5]}
	cur_text=${PIGEON_FIELDS[6]}
	[ -n "$cur_state" ] || cur_state=off
	if [ -n "$from" ]; then
		case " $from " in
		*" $cur_state "*) ;;
		*)
			pigeon_debug "$agent $state: pane $pane is $cur_state, not $from; nothing to do"
			return 0
			;;
		esac
	fi
	if [ -n "$keep" ] && [ "$state" = "$cur_state" ]; then
		text=$cur_text
	fi
	if [ "$state" = off ] && [ "$cur_state" = off ]; then
		return 0
	fi
	if [ "$state" = "$cur_state" ] && [ "$agent" = "$cur_agent" ] && [ "$text" = "$cur_text" ]; then
		pigeon_debug "$agent $state: pane $pane is already $state; not a transition"
		return 0
	fi
	# A request the pane sent to hangman still waits on the operator, so the
	# agent isn't done, whatever its turn says (lib/hooks/hangman.sh). A
	# client that died without its end holds nothing, and its entry goes with
	# this write. The check forks nothing: kill -0 is a builtin.
	PIGEON_DEAD_HOLDS=""
	if [ -n "$hold" ]; then
		pigeon_live_holds "$hold"
		if [ "$state" = done ] && [ -n "$REPLY" ]; then
			pigeon_debug "$agent done: pane $pane holds hangman request$REPLY; not done"
			return 0
		fi
	fi
	# Checked only now, so the hot path above never pays for the ps call.
	if [ -n "$pid" ] && ! pigeon_owns_terminal "$pid" "$tty"; then
		pigeon_debug "$agent $state: process $pid does not own pane $pane's terminal; dropped as a child agent's"
		return 0
	fi

	cmd=()
	for p in $PIGEON_DEAD_HOLDS; do
		cmd+=(set-option -p -t "$pane" -F @pigeon-hold "#{s/ $p-[A-Za-z0-9]*//:@pigeon-hold}" \;)
	done
	if [ "$state" = off ]; then
		cmd+=(set-option -pqu -t "$pane" @pigeon-state \;
			set-option -pqu -t "$pane" @pigeon-agent \;
			set-option -pqu -t "$pane" @pigeon-wait)
	else
		cmd+=(set-option -p -t "$pane" @pigeon-state "$state" \;
			set-option -p -t "$pane" @pigeon-agent "$agent")
		if [ -n "$text" ]; then
			pigeon_tmux_value "$text"
			cmd+=(\; set-option -p -t "$pane" @pigeon-wait "$REPLY")
		else
			cmd+=(\; set-option -pqu -t "$pane" @pigeon-wait)
		fi
	fi
	# The counter is bumped inside tmux, so two events can't both read the old
	# value. A delayed push sends only if it is unchanged.
	cmd+=(\; set-option -p -t "$pane" -F @pigeon-seq '#{e|+:#{?@pigeon-seq,#{@pigeon-seq},0},1}')
	# Attention only when nobody is looking: a transition you watch happen
	# colors nothing. tmux checks this itself, against the pane's window. The
	# same call then reads back what dispatch needs: the new counter and the
	# manual AFK flag.
	case $state in
	needs-input | done)
		cmd+=(\; if-shell -F -t "$pane" '#{==:#{window_active_clients},0}' "set-option -w -t $window @pigeon-attn 1"
			\; display-message -p -t "$pane" '#{@pigeon-seq}|#{@pigeon-afk}')
		;;
	esac
	# Setting an option redraws every client's status line at once (premise V4).
	if ! reply=$(tmux "${cmd[@]}" 2>/dev/null); then
		if [ "$(tmux display-message -p -t "$pane" '#{pane_id}' 2>/dev/null)" = "$pane" ]; then
			pigeon_log error "$agent $state: tmux refused the update of pane $pane"
		else
			pigeon_debug "$agent $state: pane $pane went away during the update"
		fi
		return 0
	fi
	pigeon_debug "$agent $state: pane $pane, was $cur_state${text:+ ($text)}"
	case $state in
	needs-input | done)
		pigeon_fields "$reply" 2
		# shellcheck source=dispatch.sh
		. "$PIGEON_ROOT/lib/dispatch.sh"
		pigeon_dispatch "$agent" "$state" "$pane" "${PIGEON_FIELDS[0]}" "${PIGEON_FIELDS[1]}"
		;;
	esac
}

# pigeon_owns_terminal PID TTY: true when process PID has TTY as its
# controlling terminal and is in that terminal's foreground process group.
#
# That is the interactive agent in the pane. Measured with Claude Code
# 2.1.332 (V2): the pane's claude owns the pane's tty as the foreground group,
# while a `claude -p` started from its Bash tool, which inherits TMUX_PANE,
# runs in a new session with no terminal (tty "?", tpgid -1). The hook
# process itself never has a terminal, so the agent's own pid is checked.
pigeon_owns_terminal() {
	local facts
	facts=$(ps -o tty= -o pgid= -o tpgid= -p "$1" 2>/dev/null) || return 1
	# shellcheck disable=SC2086 # split ps's three columns
	set -- $facts "$2"
	[ $# -eq 4 ] && [ "/dev/$1" = "$4" ] && [ "$2" = "$3" ]
}

# pigeon_pane_owns_pid PID TTY: true when process PID, or one of its
# ancestors, owns TTY as pigeon_owns_terminal means it. That is the pane's
# agent, or a command the agent runs: Claude Code's Bash tool starts each
# command in a session of its own, with no terminal, but its parent's parent
# is the agent. One ps lists every process; awk walks up from PID.
pigeon_pane_owns_pid() {
	ps -A -o pid= -o ppid= -o pgid= -o tpgid= -o tty= 2>/dev/null | awk -v pid="$1" -v tty="${2#/dev/}" '
		{ parent[$1] = $2; owns[$1] = ($5 == tty && $3 == $4) }
		END {
			for (n = 0; n < 64 && (pid in parent); n++) {
				if (owns[pid]) exit 0
				pid = parent[pid]
			}
			exit 1
		}'
}

# pigeon_live_holds HOLD: sets REPLY to the entries of HOLD, a pane's
# @pigeon-hold, whose client still runs, each after a space, and
# PIGEON_DEAD_HOLDS to the pids of those that don't. It forks nothing: kill -0
# is a builtin. A pid that another user's process took over counts as dead.
pigeon_live_holds() {
	local entry
	REPLY=""
	PIGEON_DEAD_HOLDS=""
	for entry in $1; do
		if kill -0 "${entry%%-*}" 2>/dev/null; then
			REPLY="$REPLY $entry"
		else
			PIGEON_DEAD_HOLDS="$PIGEON_DEAD_HOLDS ${entry%%-*}"
		fi
	done
}

# pigeon_reset: `pigeon reset`. Clears every pane's state and every window's
# attention on this tmux server, and turns manual AFK off. The formats, look
# options, key and hooks stay: they are configuration, owned by pigeon.tmux.
# So does @pigeon-tap, which names a pipe that is still open: a hax's watcher
# closes the pane's pipe only while it names that hax.
pigeon_reset() {
	local panes windows p w np=0 nw=0
	local -a cmd
	if ! panes=$(tmux list-panes -a -F '#{pane_id}' 2>&1); then
		printf 'pigeon reset: no tmux server: %s\n' "$panes" >&2
		return 1
	fi
	windows=$(tmux list-windows -a -F '#{window_id}') || return 1
	for p in $panes; do
		cmd+=(set-option -pqu -t "$p" @pigeon-state \; set-option -pqu -t "$p" @pigeon-agent \;
			set-option -pqu -t "$p" @pigeon-wait \; set-option -pqu -t "$p" @pigeon-seq \;
			set-option -pqu -t "$p" @pigeon-bg \; set-option -pqu -t "$p" @pigeon-hold \;
			set-option -pqu -t "$p" @pigeon-hold-seq \;)
		np=$((np + 1))
	done
	for w in $windows; do
		cmd+=(set-option -wqu -t "$w" @pigeon-attn \;)
		nw=$((nw + 1))
	done
	cmd+=(set-option -g @pigeon-afk 0)
	tmux "${cmd[@]}" || return 1
	printf 'pigeon: cleared %d panes and %d windows; manual AFK is off\n' "$np" "$nw"
}
