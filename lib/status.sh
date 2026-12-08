# shellcheck shell=bash
# `pigeon status`: what Pigeon sees on this tmux server, and whether its
# wiring points at this checkout. A hook wired to a stale private copy looks
# like it works and runs code nobody reviews, so a mismatch is a failure.

# pigeon_status: prints the report. Exits 1 if any check failed.
pigeon_status() {
	local root loaded key pkey afk ok=0
	root=$(cd "$PIGEON_ROOT" && pwd -P)
	pigeon_claude_wiring || ok=1
	pigeon_pi_wiring || ok=1
	pigeon_opencode_wiring || ok=1
	pigeon_hax_wiring || ok=1
	pigeon_hangman_wiring "$root" || ok=1
	if ! command -v jq >/dev/null 2>&1; then
		printf 'jq       not installed: Claude Code hooks and pushes need it\n'
		ok=1
	fi

	pigeon_config_load
	if [ -z "$PIGEON_CONFIG_FOUND" ]; then
		printf 'config   none at %s: tabs only, no pushes (config.example shows the keys)\n' "$PIGEON_CONFIG"
	elif [ -z "$CFG_NTFY_TOPIC" ]; then
		printf 'config   %s: no NTFY_TOPIC, so no pushes\n' "$PIGEON_CONFIG"
	else
		printf 'config   %s: ntfy %s, to %s, for %s, after %s s\n' "$PIGEON_CONFIG" "$CFG_METHOD_NTFY" \
			"$CFG_NTFY_SERVER" "$CFG_NTFY_STATES" "$CFG_NTFY_DELAY"
	fi
	if [ -n "$PIGEON_CONFIG_WARNINGS" ]; then
		printf '%s' "$PIGEON_CONFIG_WARNINGS" | sed 's/^/         /'
		ok=1
	fi
	pigeon_config_mode_warning
	if [ -n "$REPLY" ]; then
		printf '         %s\n' "$REPLY"
		ok=1
	fi
	if ! tmux list-sessions >/dev/null 2>&1; then
		printf 'tmux     no server%s\n' "${TMUX:+ at ${TMUX%%,*}}"
		return 1
	fi

	loaded=$(tmux show-options -gqv @pigeon-root)
	key=$(tmux show-options -gqv @pigeon-afk-key-bound)
	pkey=$(tmux show-options -gqv @pigeon-panes-key-bound)
	if [ -z "$loaded" ]; then
		printf "tmux     pigeon.tmux is not loaded; add to ~/.tmux.conf: run-shell '%s/pigeon.tmux'\n" "$root"
		ok=1
	elif [ "$loaded" != "$root" ]; then
		printf 'tmux     pigeon.tmux was loaded from %s, not from this checkout (%s)\n' "$loaded" "$root"
		ok=1
	else
		printf 'tmux     pigeon.tmux loaded from this checkout; AFK key: <prefix> %s, panes key: <prefix> %s\n' \
			"${key:-?}" "${pkey:-?}"
	fi

	afk=$(tmux show-options -gqv @pigeon-afk)
	if pigeon_effective_afk "$afk"; then
		PIGEON_AFK_WHY="on ($PIGEON_AFK_WHY)"
	else
		PIGEON_AFK_WHY=off
	fi
	if [ "$afk" = 1 ]; then afk=on; else afk=off; fi
	printf 'AFK      %s; manual: %s, when detached: %s, idle minutes: %s\n' "$PIGEON_AFK_WHY" "$afk" \
		"$CFG_AFK_WHEN_DETACHED" "$CFG_AFK_IDLE_MINUTES"

	# One row per pane with a state or a hangman request, which shows as
	# needs-approval unless the agent needs input: the rows `pigeon panes`
	# lists (lib/panes.sh).
	printf 'panes\n'
	if pigeon_panes_read; then
		pigeon_panes_print '  '
	else
		printf '  (tmux did not list the panes)\n'
		ok=1
	fi
	return "$ok"
}

# pigeon_hangman_wiring ROOT: whether hangman's client runs `pigeon hook
# hangman` from this checkout, as the notify command in its client.toml. It
# reads a notify written on one line, as the README shows it. With no
# client.toml there is no hangman here, which is no failure; nor is a
# client.toml with no notify, which only shows nothing. A notify that runs
# another checkout is.
pigeon_hangman_wiring() {
	local file line prog want=$1/bin/pigeon
	file=${XDG_CONFIG_HOME:-$HOME/.config}/hangman/client.toml
	if [ ! -f "$file" ]; then
		printf 'hangman  not set up (%s)\n' "$file"
		return 0
	fi
	line=$(grep -E '^[[:space:]]*notify[[:space:]]*=' "$file" | head -n 1)
	case $line in
	"")
		printf 'hangman  %s has no notify, so a request waiting on you shows nothing; add: notify = ["%s", "hook", "hangman"]\n' "$file" "$want"
		return 0
		;;
	*'"hook"'*'"hangman"'*) ;;
	*)
		printf "hangman  %s's notify doesn't run pigeon hook hangman: %s\n" "$file" "$line"
		return 0
		;;
	esac
	# The program: the array's first string.
	prog=${line#*\"}
	pigeon_notify_prog "${prog%%\"*}"
	prog=$REPLY
	if [ "$prog" != "$want" ]; then
		printf "hangman  %s's notify runs %s, not this checkout's %s\n" "$file" "${prog:-a program not on PATH}" "$want"
		return 1
	fi
	printf 'hangman  notify in %s runs this checkout\n' "$file"
}

# pigeon_notify_prog PROG: sets REPLY to the file a notify command's program
# runs: a bare name found on PATH, with every symlink followed and its
# directory made physical. Empty for a bare name that is not on PATH.
pigeon_notify_prog() {
	local prog=$1 link
	case $prog in
	*/*) ;;
	*) prog=$(command -v "$prog") || prog="" ;;
	esac
	while [ -n "$prog" ] && [ -L "$prog" ]; do
		link=$(readlink "$prog")
		case $link in
		/*) prog=$link ;;
		*) prog=${prog%/*}/$link ;;
		esac
	done
	if [ -n "$prog" ] && [ -d "${prog%/*}" ]; then
		prog=$(cd "${prog%/*}" && pwd -P)/${prog##*/}
	fi
	REPLY=$prog
}
