# shellcheck shell=bash
# Dispatch: after a transition to needs-input or done, or a hangman request
# that a pane now holds (needs-approval), send through each method in
# lib/methods/ whose condition holds and that wants the new state. Tab
# coloring is not a method: it is the state write itself, and always on.
#
# The send runs in a detached background process, never in the agent's hook:
# it sleeps for the method's settle delay, then sends only if the pane's
# @pigeon-seq is unchanged and the condition still holds. A quick flap, or the
# false done of a Stop that another Stop hook blocks, sends nothing.

# shellcheck source=config.sh
. "$PIGEON_ROOT/lib/config.sh"
# shellcheck source=afk.sh
. "$PIGEON_ROOT/lib/afk.sh"

# pigeon_dispatch AGENT STATE PANE SEQ MANUAL: called right after the write.
# SEQ is the pane's new @pigeon-seq, MANUAL the manual AFK flag, both read back
# by the write itself.
pigeon_dispatch() {
	local agent=$1 state=$2 pane=$3 seq=$4 manual=$5 file name afk=""
	pigeon_config_load
	if [ -n "$PIGEON_CONFIG_WARNINGS" ]; then
		pigeon_log warning "${PIGEON_CONFIG_WARNINGS%$'\n'}"
	fi
	for file in "$PIGEON_ROOT"/lib/methods/*.sh; do
		[ -f "$file" ] || continue
		name=${file##*/}
		name=${name%.sh}
		# shellcheck source=/dev/null # each method module
		. "$file"
		if ! "pigeon_${name}_wants" "$state"; then
			pigeon_debug "$name: pane $pane $state: not configured for it"
			continue
		fi
		"pigeon_${name}_condition"
		case $REPLY in
		always) ;;
		afk)
			if [ -z "$afk" ]; then
				if pigeon_effective_afk "$manual"; then afk=yes; else afk=no; fi
			fi
			if [ "$afk" = no ]; then
				pigeon_debug "$name: pane $pane $state: not AFK; not sent"
				continue
			fi
			;;
		*)
			pigeon_debug "$name: pane $pane $state: the method is off"
			continue
			;;
		esac
		pigeon_spawn_delivery "$name" "$agent" "$state" "$pane" "$seq"
	done
}

# pigeon_spawn_delivery NAME AGENT STATE PANE SEQ: starts pigeon_deliver in a
# detached background process and returns at once. It gets its own process
# group (set -m), so a harness that kills its hook's group doesn't take it
# with it; it ignores SIGHUP; and it holds none of the hook's pipes, which a
# harness waits on.
pigeon_spawn_delivery() {
	set -m
	(
		trap '' HUP
		exec </dev/null >/dev/null
		pigeon_deliver "$@"
	) &
	set +m
	pigeon_debug "$1: pane $4 $3: delivery started as pid $!"
}

# pigeon_notify_test: `pigeon notify-test`. Sends one push through the
# configured ntfy server at once, whatever AFK and the delay say, and reports
# the result.
pigeon_notify_test() {
	pigeon_config_load
	if [ -n "$PIGEON_CONFIG_WARNINGS" ]; then
		printf '%s' "$PIGEON_CONFIG_WARNINGS" >&2
	fi
	pigeon_config_mode_warning
	if [ -n "$REPLY" ]; then
		printf '%s\n' "$REPLY" >&2
	fi
	if [ -z "$CFG_NTFY_TOPIC" ]; then
		printf 'pigeon notify-test: no NTFY_TOPIC in %s; config.example shows the keys\n' "$PIGEON_CONFIG" >&2
		return 1
	fi
	# shellcheck source=methods/ntfy.sh
	. "$PIGEON_ROOT/lib/methods/ntfy.sh"
	if pigeon_ntfy_send done "pigeon test" "A test push from pigeon notify-test; AFK and the delay don't apply to it."; then
		printf 'pigeon notify-test: sent to %s\n' "$CFG_NTFY_SERVER"
		return 0
	fi
	printf 'pigeon notify-test: not sent: %s\n' "$PIGEON_SEND_ERROR" >&2
	return 1
}

# pigeon_deliver NAME AGENT STATE PANE SEQ: waits out the settle delay, checks
# that nothing changed, then sends. Runs in the background.
#
# needs-approval is the pane's hold, not its state, so SEQ is its
# @pigeon-hold-seq, which only a new request bumps. The push goes out if no
# request was added during the delay and one is still held: of requests sent
# together, the last one's delivery sends for all, and a request decided
# within the delay sends nothing.
pigeon_deliver() {
	local name=$1 agent=$2 state=$3 pane=$4 seq=$5 reply where window dir wait="" kind title message
	local counter=@pigeon-seq entry codes=""
	"pigeon_${name}_delay"
	if [ "$REPLY" -gt 0 ]; then
		sleep "$REPLY"
	fi
	[ "$state" != needs-approval ] || counter=@pigeon-hold-seq
	reply=$(tmux display-message -p -t "$pane" "#{pane_id}|#{$counter}|#{@pigeon-afk}|#{window_index}|#{@pigeon-hold}" 2>/dev/null)
	pigeon_fields "$reply" 5
	if [ "${PIGEON_FIELDS[0]}" != "$pane" ]; then
		pigeon_debug "$name: pane $pane $state: the pane is gone; not sent"
		return 0
	fi
	if [ "${PIGEON_FIELDS[1]}" != "$seq" ]; then
		if [ "$state" = needs-approval ]; then
			pigeon_debug "$name: pane $pane $state: another request was held during the delay, and its push goes instead; not sent"
		else
			pigeon_debug "$name: pane $pane $state: the state changed during the delay; not sent"
		fi
		return 0
	fi
	if [ "$state" = needs-approval ]; then
		pigeon_live_holds "${PIGEON_FIELDS[4]}"
		if [ -z "$REPLY" ]; then
			pigeon_debug "$name: pane $pane $state: the request was decided during the delay; not sent"
			return 0
		fi
		for entry in $REPLY; do
			codes="$codes${codes:+, }${entry#*-}"
		done
	fi
	"pigeon_${name}_condition"
	if [ "$REPLY" = afk ] && ! pigeon_effective_afk "${PIGEON_FIELDS[2]}"; then
		pigeon_debug "$name: pane $pane $state: no longer AFK; not sent"
		return 0
	fi
	# Where the agent is and what it waits on: never the prompt, never its
	# output. Free text comes one value per call.
	where=$(tmux display-message -p -t "$pane" '#{session_name}'):${PIGEON_FIELDS[3]}
	window=$(tmux display-message -p -t "$pane" '#{window_name}')
	dir=$(tmux display-message -p -t "$pane" '#{pane_current_path}')
	[ "$state" = needs-approval ] || wait=$(tmux display-message -p -t "$pane" '#{@pigeon-wait}')
	case $dir in
	/) ;;
	*) dir=${dir%/}; dir=${dir##*/}/ ;;
	esac
	message="$where $window · $dir"
	case $state in
	needs-input)
		kind=needs-input
		title="$agent needs input"
		message="$message${wait:+ · $wait}"
		;;
	needs-approval)
		# A client a person ran by hand has no agent in the pane.
		kind=needs-approval
		title="${agent:-a command} needs approval"
		message="$message · hangman $codes"
		;;
	*)
		if [ -n "$wait" ]; then
			kind=error
			title="$agent stopped: $wait"
		else
			kind=done
			title="$agent is done"
		fi
		;;
	esac
	pigeon_clean_text "$title" 120
	title=$REPLY
	pigeon_clean_text "$message" 250
	message=$REPLY
	if "pigeon_${name}_send" "$kind" "$title" "$message"; then
		pigeon_debug "$name: pane $pane $state: sent"
	else
		pigeon_log error "$name: pane $pane $state: not sent: $PIGEON_SEND_ERROR"
	fi
	pigeon_config_mode_warning
	if [ -n "$REPLY" ]; then
		pigeon_log warning "$REPLY"
	fi
}
