# shellcheck shell=bash
# AFK Mode. Being AFK describes the user, not a session, so the manual flag is
# the global tmux option @pigeon-afk, which <prefix> BSpace toggles. Two rules
# in the config file also count as AFK, both off by default, and both look at
# the whole tmux server:
#
#   AFK_WHEN_DETACHED=on   no client is attached
#   AFK_IDLE_MINUTES=N     no attached client has had input for N minutes.
#                          With no client attached, none has had input, so
#                          this holds too.
#
# Effective AFK is worked out when an event arrives, and again before a
# delayed push is sent, so no daemon is needed.

# pigeon_effective_afk [MANUAL]: true when AFK holds. MANUAL is @pigeon-afk's
# value when the caller has it; otherwise it is read. Sets PIGEON_AFK_WHY to
# the rule that holds (manual, detached or idle). Needs pigeon_config_load.
pigeon_effective_afk() {
	local manual=${1-} activity newest=0 now t
	PIGEON_AFK_WHY=""
	if [ $# -eq 0 ]; then
		manual=$(tmux show-options -gqv @pigeon-afk 2>/dev/null)
	fi
	if [ "$manual" = 1 ]; then
		PIGEON_AFK_WHY=manual
		return 0
	fi
	if [ "$CFG_AFK_WHEN_DETACHED" != on ] && [ "$CFG_AFK_IDLE_MINUTES" -eq 0 ]; then
		return 1
	fi
	# One line per attached client: the time of its last input, in seconds.
	activity=$(tmux list-clients -F '#{client_activity}' 2>/dev/null)
	if [ -z "$activity" ]; then
		PIGEON_AFK_WHY=detached
		[ "$CFG_AFK_WHEN_DETACHED" = on ] && return 0
		PIGEON_AFK_WHY=idle
		return 0
	fi
	[ "$CFG_AFK_IDLE_MINUTES" -gt 0 ] || return 1
	for t in $activity; do
		[ "$t" -gt "$newest" ] && newest=$t
	done
	now=$(date +%s)
	if [ $((now - newest)) -gt $((CFG_AFK_IDLE_MINUTES * 60)) ]; then
		PIGEON_AFK_WHY=idle
		return 0
	fi
	return 1
}

# pigeon_afk_cmd [on|off|toggle|status]: `pigeon afk`. The same flag the key
# toggles, for scripts.
pigeon_afk_cmd() {
	local action=${1:-status} manual
	case $action in
	on) tmux set-option -g @pigeon-afk 1 || return 1 ;;
	off) tmux set-option -g @pigeon-afk 0 || return 1 ;;
	toggle) tmux set-option -gF @pigeon-afk '#{?#{==:#{@pigeon-afk},1},0,1}' || return 1 ;;
	status) ;;
	*)
		printf 'usage: pigeon afk [on|off|toggle|status]\n' >&2
		return 2
		;;
	esac
	manual=$(tmux show-options -gqv @pigeon-afk) || return 1
	pigeon_config_load
	if pigeon_effective_afk "$manual"; then
		printf 'AFK: on (%s)\n' "$PIGEON_AFK_WHY"
	else
		printf 'AFK: off\n'
	fi
	if [ "$action" = status ]; then
		[ "$manual" = 1 ] && manual=on || manual=off
		printf '  manual: %s\n  when detached: %s\n  idle minutes: %s\n' \
			"$manual" "$CFG_AFK_WHEN_DETACHED" "$CFG_AFK_IDLE_MINUTES"
	fi
}
