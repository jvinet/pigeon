# shellcheck shell=bash
# Shared helpers: the log, event mode, and text cleanup. Sourced by bin/pigeon.
#
# Every file in lib/ runs under bash 3.2 (see AGENTS.md) and defines functions
# only, so sourcing one has no effect of its own.

# The log. Errors go here, never to stdout: an agent reads a hook's stdout.
: "${PIGEON_LOG:=${XDG_STATE_HOME:-$HOME/.local/state}/pigeon/pigeon.log}"
PIGEON_LOG_MAX_BYTES=262144

# pigeon_log LEVEL MESSAGE: appends a line to the log, and keeps one older
# log of PIGEON_LOG_MAX_BYTES. It never fails and never writes to stdout.
pigeon_log() {
	local level=$1 dir size
	shift
	dir=${PIGEON_LOG%/*}
	[ -d "$dir" ] || mkdir -p "$dir" 2>/dev/null || return 0
	if [ -f "$PIGEON_LOG" ]; then
		size=$(wc -c <"$PIGEON_LOG" 2>/dev/null) || size=0
		size=${size//[!0-9]/}
		if [ "${size:-0}" -gt "$PIGEON_LOG_MAX_BYTES" ]; then
			mv -f "$PIGEON_LOG" "$PIGEON_LOG.1" 2>/dev/null
		fi
	fi
	printf '%s %s [%s] %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$level" "$$" "$*" >>"$PIGEON_LOG" 2>/dev/null
	return 0
}

# pigeon_debug MESSAGE: logs only when PIGEON_DEBUG is set. Tests wait for
# these lines, which mark decisions that leave nothing else to observe.
pigeon_debug() {
	if [ -n "${PIGEON_DEBUG:-}" ]; then
		pigeon_log debug "$@"
	fi
	return 0
}

# pigeon_event_mode: for the commands an agent runs. Nothing reaches stdout,
# stray stderr goes to the log, and the exit status is always 0, so Pigeon
# can never break or block the agent that runs it.
pigeon_event_mode() {
	local dir=${PIGEON_LOG%/*}
	# Keep a terminal stderr for pigeon_complain. Never keep a pipe: a
	# harness waits for its hook's stderr to close, and a background child
	# holding a copy would make it wait for that child.
	if [ -t 2 ]; then
		exec 9>&2
		PIGEON_TTY_ERR=1
	fi
	exec >/dev/null
	[ -d "$dir" ] || mkdir -p "$dir" 2>/dev/null
	if { : 2>>"$PIGEON_LOG"; } 2>/dev/null; then
		exec 2>>"$PIGEON_LOG"
	else
		exec 2>/dev/null
	fi
	trap 'exit 0' EXIT
}

# pigeon_complain MESSAGE: an error in how Pigeon was called. Logged, and
# also shown when a person ran the command in a terminal.
pigeon_complain() {
	pigeon_log error "$*"
	if [ -n "${PIGEON_TTY_ERR:-}" ]; then
		printf '%s\n' "$*" >&9
	fi
	return 0
}

# pigeon_clean_text TEXT [MAX]: sets REPLY to TEXT with each control
# character replaced by a space, surrounding spaces trimmed, and at most MAX
# characters (default 100) kept. A value Pigeon stores or sends goes through
# it, so it holds no newline or escape sequence.
pigeon_clean_text() {
	local text=$1 max=${2:-100}
	text=${text//[[:cntrl:]]/ }
	text=${text#"${text%%[![:space:]]*}"}
	text=${text%"${text##*[![:space:]]}"}
	REPLY=${text:0:max}
}

# pigeon_fields TEXT N: splits TEXT on '|' into PIGEON_FIELDS[0] to
# PIGEON_FIELDS[N-1]. The last field keeps the rest of TEXT, '|' included,
# so a reply puts its one free-text value last. Empty fields are kept.
#
# The separator is printable because tmux prints a control character as an
# octal escape on some versions (3.5a prints \037 as four characters; 3.8
# prints it raw). No subshell and no here-string, which bash 3.2 writes to a
# temporary file.
# shellcheck disable=SC2034 # PIGEON_FIELDS is this function's output
pigeon_fields() {
	local rest=$1 n=$2 i=0
	PIGEON_FIELDS=()
	while [ $((i + 1)) -lt "$n" ]; do
		PIGEON_FIELDS[i]=${rest%%|*}
		case $rest in
		*"|"*) rest=${rest#*|} ;;
		*) rest="" ;;
		esac
		i=$((i + 1))
	done
	PIGEON_FIELDS[i]=$rest
}
