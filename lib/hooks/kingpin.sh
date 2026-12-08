# shellcheck shell=bash
# `pigeon hook kingpin <event>`: kingpin runs it, as the notify command in its
# config.yaml, each time a run changes in a way its person would want to know.
#
# kingpin runs its workers headless, each in a process group of its own, so a
# claude or pi worker's own events are dropped as a child agent's
# (pigeon_owns_terminal), and a hax worker's output is kingpin's pipe, never a
# pane's. Whether the run works, waits on its person, or stopped or ended is
# kingpin's to say. kingpin runs in the pane, and adds, among others:
#
#   KINGPIN_PID           the kingpin that runs the loop: it owns the pane's
#                         terminal, as an agent does
#   KINGPIN_QUESTIONS     questions: how many wait on the person
#   KINGPIN_PAUSED_ROLE   paused: the role whose turn the person stopped
#   KINGPIN_REASON        stopped and ended: the first line of why
#   KINGPIN_READY         ended: true when a review found the PR ready to merge
#
#   running     running
#   questions   needs-input, waiting on "2 questions"
#   paused      needs-input, waiting on "lead's turn stopped"
#   stopped     done, stopped on the reason
#   ended       done; stopped on the reason when it is not ready to merge
#   exit        off, unless the pane is kingpin's done that nobody has seen

# pigeon_hook_kingpin EVENT: `pigeon hook kingpin`. Runs in event mode.
pigeon_hook_kingpin() {
	local event=${1-} pid=${KINGPIN_PID-} n=${KINGPIN_QUESTIONS-} state text=""
	if [ $# -ne 1 ]; then
		pigeon_complain "pigeon hook kingpin: one argument, the event, not '$*'; kingpin's notify command passes it"
		return 0
	fi
	case $pid in
	"" | *[!0-9]*)
		pigeon_complain "pigeon hook kingpin $event: KINGPIN_PID is not a process id: '$pid'"
		return 0
		;;
	esac
	case $event in
	running) state=running ;;
	questions)
		state=needs-input
		case $n in
		1) text="1 question" ;;
		"" | *[!0-9]*) text=questions ;;
		*) text="$n questions" ;;
		esac
		;;
	paused)
		state=needs-input
		text="turn stopped"
		if [ -n "${KINGPIN_PAUSED_ROLE-}" ]; then
			text="$KINGPIN_PAUSED_ROLE's turn stopped"
		fi
		;;
	stopped)
		state=done
		text=${KINGPIN_REASON:-stopped}
		;;
	ended)
		state=done
		# A run that ended ready to merge is done; any other end stopped it.
		if [ "${KINGPIN_READY-}" != true ]; then
			text=${KINGPIN_REASON:-ended}
		fi
		;;
	exit)
		pigeon_kingpin_exit "$pid"
		return 0
		;;
	*)
		pigeon_complain "pigeon hook kingpin: unknown event '$event': running, questions, paused, stopped, ended or exit"
		return 0
		;;
	esac
	pigeon_clean_text "$text"
	pigeon_transition kingpin "$state" "$REPLY" "" "" "$pid"
}

# pigeon_kingpin_exit PID: the kingpin that ran the loop exits. Its pane goes
# off, as for an agent's session end, unless it shows kingpin's done and its
# window has attention: nobody has looked since the run stopped or ended.
# kingpin's console exits as its run ends, and the red tab would go with it.
# A pane that shows another agent, or none, is left alone.
pigeon_kingpin_exit() {
	local pane reply
	pigeon_in_tmux || return 0
	pane=$TMUX_PANE
	# A pane option the pane doesn't set is its window's, so @pigeon-attn
	# reads the window's attention.
	reply=$(tmux display-message -p -t "$pane" '#{pane_id}|#{@pigeon-state}|#{@pigeon-agent}|#{@pigeon-attn}' 2>/dev/null)
	pigeon_fields "$reply" 4
	if [ "${PIGEON_FIELDS[0]}" != "$pane" ]; then
		pigeon_debug "kingpin exit: pane $pane does not exist; nothing to do"
		return 0
	fi
	if [ "${PIGEON_FIELDS[2]}" != kingpin ]; then
		pigeon_debug "kingpin exit: pane $pane shows ${PIGEON_FIELDS[2]:-no agent}; nothing to do"
		return 0
	fi
	if [ "${PIGEON_FIELDS[1]}" = done ] && [ "${PIGEON_FIELDS[3]}" = 1 ]; then
		pigeon_debug "kingpin exit: pane $pane is done, and nobody has seen it; kept"
		return 0
	fi
	pigeon_transition kingpin off "" "" "" "$1"
}
