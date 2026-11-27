# shellcheck shell=bash
# The config file: what Pigeon does, and the ntfy credentials. tmux options say
# how it looks. The file is optional: without it, Pigeon colors tabs and
# toggles AFK, and sends no pushes.
#
# It is KEY=value lines, parsed here and never sourced, so it can't run code.
# A value may be quoted with '...' or "..." (no escapes inside). As in the
# shell, a '#' that follows whitespace, including the whitespace after '=',
# starts a comment; a '#' inside a value stays. config.example lists the keys.

: "${PIGEON_CONFIG:=${XDG_CONFIG_HOME:-$HOME/.config}/pigeon/config}"

PIGEON_CONFIG_KEYS="NTFY_SERVER NTFY_TOPIC NTFY_TOKEN NTFY_USER NTFY_PASSWORD NTFY_STATES NTFY_DELAY METHOD_NTFY AFK_WHEN_DETACHED AFK_IDLE_MINUTES"

# pigeon_config_defaults: sets each CFG_<KEY> to its default.
# shellcheck disable=SC2034 # the CFG_ variables are this module's output
pigeon_config_defaults() {
	CFG_NTFY_SERVER=https://ntfy.sh
	CFG_NTFY_TOPIC=""
	CFG_NTFY_TOKEN=""
	CFG_NTFY_USER=""
	CFG_NTFY_PASSWORD=""
	CFG_NTFY_STATES=needs-input,needs-approval,done
	CFG_NTFY_DELAY=10
	CFG_METHOD_NTFY=afk
	CFG_AFK_WHEN_DETACHED=off
	CFG_AFK_IDLE_MINUTES=0
}

# pigeon_config_load: reads $PIGEON_CONFIG into the CFG_<KEY> variables, over
# the defaults. Each problem is appended to PIGEON_CONFIG_WARNINGS, one per
# line, and the key keeps its default. A missing file is no problem.
pigeon_config_load() {
	local line key value lead n=0
	pigeon_config_defaults
	PIGEON_CONFIG_WARNINGS=""
	PIGEON_CONFIG_FOUND=""
	[ -f "$PIGEON_CONFIG" ] || return 0
	if [ ! -r "$PIGEON_CONFIG" ]; then
		pigeon_config_warn "$PIGEON_CONFIG can't be read"
		return 0
	fi
	# shellcheck disable=SC2034 # read by pigeon status
	PIGEON_CONFIG_FOUND=1
	while IFS= read -r line || [ -n "$line" ]; do
		n=$((n + 1))
		# A CRLF line's \r is whitespace to every trim below.
		line=${line#"${line%%[![:space:]]*}"}
		case $line in
		"" | "#"*) continue ;;
		*=*) ;;
		*)
			pigeon_config_warn "line $n is not KEY=value"
			continue
			;;
		esac
		key=${line%%=*}
		key=${key%"${key##*[![:space:]]}"}
		value=${line#*=}
		lead=${value%%[![:space:]]*}
		value=${value#"$lead"}
		case " $PIGEON_CONFIG_KEYS " in
		*" $key "*) ;;
		*)
			pigeon_config_warn "line $n: unknown key $key"
			continue
			;;
		esac
		case $value in
		\'*)
			value=${value#\'}
			case $value in
			*\'*) value=${value%%\'*} ;;
			*)
				pigeon_config_warn "line $n: $key's quote is not closed"
				continue
				;;
			esac
			;;
		\"*)
			value=${value#\"}
			case $value in
			*\"*) value=${value%%\"*} ;;
			*)
				pigeon_config_warn "line $n: $key's quote is not closed"
				continue
				;;
			esac
			;;
		*)
			# As in the shell, a '#' that begins a word starts a comment:
			# one after whitespace, including the whitespace after '='. So
			# `KEY=   # note` is empty, while a '#' inside a word, as in a
			# password, stays.
			[ -z "$lead" ] || value=" $value"
			value=${value%%[[:space:]]#*}
			value=${value#"${value%%[![:space:]]*}"}
			value=${value%"${value##*[![:space:]]}"}
			;;
		esac
		pigeon_config_set "$n" "$key" "$value"
	done <"$PIGEON_CONFIG"
}

# pigeon_config_set LINE KEY VALUE: checks VALUE and stores it in CFG_<KEY>.
pigeon_config_set() {
	local n=$1 key=$2 value=$3 s
	case $key in
	NTFY_DELAY | AFK_IDLE_MINUTES)
		case $value in
		"" | *[!0-9]*)
			pigeon_config_warn "line $n: $key must be a whole number of $([ "$key" = NTFY_DELAY ] && echo seconds || echo minutes), not '$value'"
			return 0
			;;
		esac
		value=$((10#$value))
		;;
	METHOD_NTFY)
		case $value in
		always | afk | off) ;;
		*)
			pigeon_config_warn "line $n: METHOD_NTFY must be always, afk or off, not '$value'"
			return 0
			;;
		esac
		;;
	AFK_WHEN_DETACHED)
		case $value in
		on | off) ;;
		*)
			pigeon_config_warn "line $n: AFK_WHEN_DETACHED must be on or off, not '$value'"
			return 0
			;;
		esac
		;;
	NTFY_STATES)
		for s in ${value//,/ }; do
			case $s in
			needs-input | needs-approval | done) ;;
			*)
				pigeon_config_warn "line $n: NTFY_STATES can hold needs-input, needs-approval and done, not '$s'"
				return 0
				;;
			esac
		done
		;;
	NTFY_SERVER)
		case $value in
		http://?* | https://?*) value=${value%/} ;;
		*)
			pigeon_config_warn "line $n: NTFY_SERVER must start with https:// or http://, not '$value'"
			return 0
			;;
		esac
		;;
	esac
	# KEY is one of PIGEON_CONFIG_KEYS, so the name is safe.
	printf -v "CFG_$key" '%s' "$value"
}

pigeon_config_warn() {
	PIGEON_CONFIG_WARNINGS="$PIGEON_CONFIG_WARNINGS$PIGEON_CONFIG: $*
"
}

# pigeon_config_mode_warning: sets REPLY to a warning when group or others
# can read the config file, which may hold a token or a password. Empty when
# the file is private or missing. One find, so not on the hot path.
pigeon_config_mode_warning() {
	REPLY=""
	[ -f "$PIGEON_CONFIG" ] || return 0
	if [ -n "$(find "$PIGEON_CONFIG" -prune \( -perm -040 -o -perm -004 \) 2>/dev/null)" ]; then
		REPLY="$PIGEON_CONFIG can be read by group or others; it may hold a token or a password: chmod 600 $PIGEON_CONFIG"
	fi
}
