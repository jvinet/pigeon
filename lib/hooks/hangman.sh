# shellcheck shell=bash
# `pigeon hook hangman wait|end`: hangman's client runs it, as the notify
# command in its client.toml, when its request starts waiting for the
# operator's decision and when it stops. While a pane holds a request, its tab
# shows needs-approval, and a push says so.
#
# The client runs in the agent's Bash tool, so TMUX_PANE names the agent's
# pane. hangman adds, among others:
#
#   HANGMAN_PID            the client's process id
#   HANGMAN_REQUEST_CODE   the request's short code, as the operator's list shows it
#
# A pane's requests are its @pigeon-hold: " PID-CODE" entries, one per client
# that waits. A wait appends its entry and an end removes it, each inside
# tmux, so two requests that start or end together can't lose each other. The
# separator is '-': a ':' in the pattern of tmux's s/// format modifier breaks
# it, and the whole value expands to nothing (tmux 3.8).
#
# The hold is not the agent's state, which stays in @pigeon-state underneath:
# a request can outlive the tool call that sent it (V8), and the agent's
# running and done must not end it. pigeon.tmux shows a held pane as
# needs-approval, and pigeon_transition holds back a done while it lasts.

# pigeon_hook_hangman EVENT: `pigeon hook hangman`. Runs in event mode.
pigeon_hook_hangman() {
	local event=${1-} pid=${HANGMAN_PID-} code=${HANGMAN_REQUEST_CODE-} pane reply window tty agent hold p
	local -a cmd
	if [ $# -ne 1 ] || { [ "$event" != wait ] && [ "$event" != end ]; }; then
		pigeon_complain "pigeon hook hangman: one argument, wait or end, not '$*'; hangman's notify command passes it"
		return 0
	fi
	case $pid in
	"" | *[!0-9]*)
		pigeon_complain "pigeon hook hangman $event: HANGMAN_PID is not a process id: '$pid'"
		return 0
		;;
	esac
	case $code in
	*[!A-Za-z0-9]*)
		pigeon_complain "pigeon hook hangman $event: HANGMAN_REQUEST_CODE is not a request code: '$code'"
		return 0
		;;
	esac
	pigeon_in_tmux || return 0
	pane=$TMUX_PANE
	# No free text: an agent's name and the entries hold no '|'.
	reply=$(tmux display-message -p -t "$pane" \
		'#{pane_id}|#{window_id}|#{pane_tty}|#{@pigeon-agent}|#{@pigeon-hold}' 2>/dev/null)
	pigeon_fields "$reply" 5
	if [ "${PIGEON_FIELDS[0]}" != "$pane" ]; then
		pigeon_debug "hangman $event: pane $pane does not exist; nothing to do"
		return 0
	fi
	window=${PIGEON_FIELDS[1]}
	tty=${PIGEON_FIELDS[2]}
	agent=${PIGEON_FIELDS[3]}
	hold=${PIGEON_FIELDS[4]}

	if [ "$event" = end ]; then
		case " $hold " in
		*" $pid-"*) ;;
		*)
			pigeon_debug "hangman end: pane $pane holds no request of client $pid"
			return 0
			;;
		esac
		tmux set-option -p -t "$pane" -F @pigeon-hold "#{s/ $pid-[A-Za-z0-9]*//:@pigeon-hold}" 2>/dev/null
		pigeon_debug "hangman end: pane $pane let request ${code:-?} of client $pid go"
		return 0
	fi

	case " $hold " in
	*" $pid-"*)
		pigeon_debug "hangman wait: pane $pane already holds client $pid's request; not a transition"
		return 0
		;;
	esac
	# Only the pane's own agent, or a command it runs, holds the pane. An
	# OpenCode bash tool runs in a service every TUI shares, whose TMUX_PANE
	# is whichever pane started it (V3).
	if ! pigeon_pane_owns_pid "$pid" "$tty"; then
		pigeon_debug "hangman wait: client $pid is not run by pane $pane's agent; dropped"
		return 0
	fi
	# A client killed before its end left its entry behind: it goes now.
	pigeon_live_holds "$hold"
	cmd=()
	for p in $PIGEON_DEAD_HOLDS; do
		cmd+=(set-option -p -t "$pane" -F @pigeon-hold "#{s/ $p-[A-Za-z0-9]*//:@pigeon-hold}" \;)
	done
	# The counter counts requests, so a delayed push sends only for a hold
	# that took no new request during the delay. Attention as for a state:
	# only when nobody views the window.
	cmd+=(set-option -p -a -t "$pane" @pigeon-hold " $pid-$code" \;
		set-option -p -t "$pane" -F @pigeon-hold-seq '#{e|+:#{?@pigeon-hold-seq,#{@pigeon-hold-seq},0},1}' \;
		if-shell -F -t "$pane" '#{==:#{window_active_clients},0}' "set-option -w -t $window @pigeon-attn 1" \;
		display-message -p -t "$pane" '#{@pigeon-hold-seq}|#{@pigeon-afk}')
	if ! reply=$(tmux "${cmd[@]}" 2>/dev/null); then
		pigeon_log error "hangman wait: tmux refused the update of pane $pane"
		return 0
	fi
	pigeon_debug "hangman wait: pane $pane holds request ${code:-?} of client $pid"
	pigeon_fields "$reply" 2
	# shellcheck source=../dispatch.sh
	. "$PIGEON_ROOT/lib/dispatch.sh"
	pigeon_dispatch "$agent" needs-approval "$pane" "${PIGEON_FIELDS[0]}" "${PIGEON_FIELDS[1]}"
}
