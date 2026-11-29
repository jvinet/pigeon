# shellcheck shell=bash
# hax: `pigeon run hax` starts hax with a tap on its pane, and `pigeon hook
# hax` is that tap. hax runs no hooks. It reports its state to the terminal
# instead, as an OSC 7501 escape sequence in its own output (hax after 0.7.0):
#
#   ESC ] 7501 ; state=working:app=hax ESC \
#
# tmux keeps an OSC it doesn't know to itself: no format, hook or outer
# terminal sees it (V12). But `pipe-pane -O` hands a command the pane's raw
# output, reports included, as hax draws it (V13). So the launcher opens a
# pipe on the pane, then execs hax, and the tap reads hax's output from the
# pipe:
#
#   working   running
#   blocked   needs-input: enter to continue (hax's max_turns pause)
#   done      done
#   error     done, with the error "error"
#   idle      off at startup, and after Esc or a pause (the report before it
#             was working). After done, blocked or error it means only that
#             you typed at the prompt, and the state stays.
#   clear     off: hax exits, or stops on Ctrl-Z (and reports again on fg)
#
# The tap matches the escape sequence, never words: hax's spinner draws
# "working..." as text. hax writes the model's text to the terminal as it is
# (hax 059d3ab), so a model can forge a report; the next real one replaces it.
#
# Exec keeps hax in the launcher's process, so the pane's window is still
# named hax, Ctrl-C and Ctrl-Z reach hax as they would without Pigeon, and
# the launcher's pid is hax's. A pipe that hax alone holds open, the
# lifeline, tells a watcher when hax has exited (V15), and the watcher closes
# the tap.

# What the tap takes from the pane's environment. tmux runs a pipe-pane
# command with the environment its server started with (V14): no TMUX or
# TMUX_PANE, and none of the pane's own settings. The launcher passes each of
# these, or unsets it when the pane has it unset.
PIGEON_TAP_ENV="TMUX TMUX_PANE PATH HOME LANG LC_ALL LC_CTYPE XDG_CONFIG_HOME XDG_STATE_HOME PIGEON_CONFIG PIGEON_LOG PIGEON_DEBUG"

# Launchers one hax may run under: each hax subagent that hax starts through
# pigeon run hax adds one. More than this is a `hax` on PATH that runs
# pigeon run hax itself, which would exec it forever.
PIGEON_RUN_MAX_DEPTH=8

# pigeon_run_hax ARGS: `pigeon run hax`. Opens the tap on the pane, then
# execs hax with ARGS. Pigeon's own failures are logged and never keep hax
# from starting: whatever happens, this ends in hax or in an error a shell
# would give for a missing hax.
pigeon_run_hax() {
	local hax=${PIGEON_HAX:-} depth=${PIGEON_RUN_DEPTH:-0}
	[ -n "$hax" ] || hax=$(type -P hax 2>/dev/null)
	if [ -z "$hax" ]; then
		printf 'pigeon run hax: hax is not on PATH; PIGEON_HAX names it\n' >&2
		return 127
	fi
	case $depth in
	"" | *[!0-9]*) depth=0 ;;
	esac
	if [ "$depth" -ge "$PIGEON_RUN_MAX_DEPTH" ]; then
		printf 'pigeon run hax: %s runs pigeon run hax again; set PIGEON_HAX to the hax binary\n' "$hax" >&2
		return 126
	fi
	export PIGEON_RUN_DEPTH=$((depth + 1))
	# A tap needs a pane that hax draws on. Outside tmux, or with its output
	# going to a pipe (hax -p in a script), hax runs as it would without
	# Pigeon.
	if pigeon_in_tmux && [ -t 0 ] && [ -t 1 ] && pigeon_hax_may_tap; then
		# The lifeline goes first, so a tap never opens without its watcher.
		# Its write end is fd 7, which hax inherits and holds until it exits
		# (event mode keeps fd 9).
		exec 7> >(pigeon_hax_watch "$TMUX_PANE" "$$")
		pigeon_hax_open_tap
	fi
	exec "$hax" "$@"
}

# pigeon_hax_may_tap: true when the tap may open on $TMUX_PANE. A pane takes
# one pipe at a time, so one that already pipes its output to anything but a
# tap keeps that pipe, and hax runs there untracked. Sets PIGEON_TAP_OLD to
# the hax whose tap the new one replaces, if any.
pigeon_hax_may_tap() {
	local pane=$TMUX_PANE reply
	reply=$(tmux display-message -p -t "$pane" '#{pane_id}|#{pane_pipe}|#{@pigeon-tap}' 2>/dev/null)
	pigeon_fields "$reply" 3
	if [ "${PIGEON_FIELDS[0]}" != "$pane" ]; then
		pigeon_debug "run hax: pane $pane does not exist; no tap"
		return 1
	fi
	if [ "${PIGEON_FIELDS[1]}" = 1 ] && [ -z "${PIGEON_FIELDS[2]}" ]; then
		pigeon_log warning "run hax: pane $pane already pipes its output elsewhere (pipe-pane), so hax runs untracked there"
		return 1
	fi
	PIGEON_TAP_OLD=${PIGEON_FIELDS[2]}
}

# pigeon_hax_open_tap: opens the tap on $TMUX_PANE, and names this hax in the
# pane's @pigeon-tap in the same call. It replaces the tap of an earlier hax
# in the pane: one stopped with Ctrl-Z, or one whose lifeline a process it
# started still holds. The hax that runs now is the one to follow.
pigeon_hax_open_tap() {
	local pane=$TMUX_PANE
	pigeon_hax_tap_command "$$" || return 0
	if ! tmux pipe-pane -O -t "$pane" "$REPLY" \; set-option -p -t "$pane" @pigeon-tap "$$" 2>/dev/null; then
		pigeon_log error "run hax: tmux refused the tap on pane $pane"
		return 0
	fi
	pigeon_debug "run hax: pane $pane taps hax $$${PIGEON_TAP_OLD:+, replacing the tap of hax $PIGEON_TAP_OLD}"
}

# pigeon_hax_tap_command PID: sets REPLY to the shell command that pipe-pane
# runs: this checkout's tap, for hax PID, with the variables in
# PIGEON_TAP_ENV as the pane has them. Each value is single-quoted for sh.
# tmux runs the command through strftime, then expands it as a format, so
# each '%' and each '#' is doubled. TMUX_PANE always holds a '%': with
# '%0' in it, tmux 3.5a on musl ran nothing at all, and %H became the hour on
# 3.5a and 3.8 alike.
pigeon_hax_tap_command() {
	local root name value q="'\\''" env=""
	root=$(cd "$PIGEON_ROOT" && pwd -P) || return 1
	for name in $PIGEON_TAP_ENV; do
		if [ -n "${!name+x}" ]; then
			value=${!name}
			env="$env $name='${value//\'/$q}'"
		else
			env=" -u $name$env"
		fi
	done
	REPLY="exec env$env '${root//\'/$q}/bin/pigeon' hook hax $1"
	REPLY=${REPLY//\%/%%}
	REPLY=${REPLY//\#/##}
}

# pigeon_hax_watch PANE PID: the lifeline's reader, in a process substitution
# that hax PID inherits as its child. It reads until hax, the pipe's only
# writer, has exited, then closes the tap on PANE if it is still hax PID's,
# in one tmux call.
#
# It shares hax's process group, so the terminal's Ctrl-C, Ctrl-\ and Ctrl-Z
# reach it too. bash already ignores SIGINT and SIGQUIT in it, as in any
# asynchronous command run without job control; the trap keeps that, and adds
# SIGTSTP. Without it, Ctrl-Z stopped the watcher with hax, and once that hax
# was killed, the stopped watcher's orphaned group got SIGHUP, and it died
# with the tap still open (measured, 2026-11-28).
pigeon_hax_watch() {
	trap '' INT QUIT TSTP
	exec >/dev/null 2>&1
	while read -r _; do :; done
	tmux if-shell -F -t "$1" "#{==:#{@pigeon-tap},$2}" "pipe-pane -t $1 ; set-option -p -u -t $1 @pigeon-tap"
	pigeon_debug "hax $2 exited; its tap on pane $1 closed, unless a newer hax's had replaced it"
}

# pigeon_hook_hax PID: `pigeon hook hax`, the tap, which pipe-pane runs with
# the pane's output on stdin. PID is hax's. Runs in event mode, until the
# pipe closes.
pigeon_hook_hax() {
	local pid=${1-} rec payload state last=""
	case $pid in
	"" | *[!0-9]*)
		pigeon_complain "pigeon hook hax: takes hax's process id, not '$pid'; pigeon run hax passes it"
		return 0
		;;
	esac
	if ! pigeon_in_tmux; then
		pigeon_complain "pigeon hook hax: TMUX and TMUX_PANE must name hax's pane; pigeon run hax passes them"
		return 0
	fi
	pigeon_debug "hax tap: pane $TMUX_PANE follows hax $pid"
	# A record runs from one ESC to the next, so a report is one record however
	# tmux splits the output it hands on. hax ends a report with ST (ESC \),
	# whose ESC ends the record at once.
	while IFS= read -r -d $'\e' rec; do
		case $rec in
		']7501;'*) ;;
		*) continue ;;
		esac
		# key=value pairs, separated by ':'. A BEL ends a report too.
		payload=:${rec#]7501;}
		payload=${payload%%$'\a'*}
		case $payload in
		*:state=*) ;;
		*) continue ;;
		esac
		state=${payload#*:state=}
		state=${state%%:*}
		# A state the tap doesn't know is no report before an idle.
		if pigeon_hax_report "$state" "$last" "$pid"; then
			last=$state
		fi
	done
	pigeon_hax_tap_closed "$pid"
}

# pigeon_hax_report STATE LAST PID: acts on one report, LAST being the one
# before it, and returns 1 for a state it doesn't know. running, needs-input
# and done pass PID, so they count only while hax owns the pane's terminal.
# off never does: hax has handed the terminal back by the time the tap reads
# the clear of a Ctrl-Z or of its exit.
pigeon_hax_report() {
	local state=$1 last=$2 pid=$3
	case $state in
	working) pigeon_transition hax running "" "" "" "$pid" ;;
	blocked) pigeon_transition hax needs-input "enter to continue" "" "" "$pid" ;;
	done) pigeon_transition hax done "" "" "" "$pid" ;;
	error) pigeon_transition hax done error "" "" "$pid" ;;
	idle)
		case $last in
		"" | working | clear) pigeon_transition hax off "" ;;
		*) pigeon_debug "hax idle after $last: typed at the prompt; pane $TMUX_PANE keeps its state" ;;
		esac
		;;
	clear) pigeon_transition hax off "" ;;
	*)
		pigeon_clean_text "$state" 40
		pigeon_debug "hax tap: unknown state '$REPLY'; ignored"
		return 1
		;;
	esac
	return 0
}

# pigeon_hax_tap_closed PID: the tap's input has ended. hax exited and its
# watcher closed the tap, the pane closed, or another pipe-pane took the
# pane. The pane goes off, unless a newer hax's tap took it, in which case
# its state is that hax's.
pigeon_hax_tap_closed() {
	local pid=$1 pane=$TMUX_PANE reply
	reply=$(tmux display-message -p -t "$pane" '#{pane_id}|#{@pigeon-tap}' 2>/dev/null)
	pigeon_fields "$reply" 2
	if [ "${PIGEON_FIELDS[0]}" != "$pane" ]; then
		pigeon_debug "hax tap: pane $pane is gone"
		return 0
	fi
	case ${PIGEON_FIELDS[1]} in
	"" | "$pid") ;;
	*)
		pigeon_debug "hax tap: pane $pane follows hax ${PIGEON_FIELDS[1]} now; hax $pid's tap leaves its state"
		return 0
		;;
	esac
	# A pipe-pane of yours closed this tap and left its name behind.
	tmux if-shell -F -t "$pane" "#{==:#{@pigeon-tap},$pid}" "set-option -p -u -t $pane @pigeon-tap" 2>/dev/null
	pigeon_debug "hax tap: hax $pid's tap closed; pane $pane goes off"
	pigeon_transition hax off ""
}
