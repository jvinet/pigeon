# shellcheck shell=bash
# The ntfy method: a push to a phone through an ntfy server (https://ntfy.sh,
# or your own, with a token or a user and password).
#
# A method module is lib/methods/NAME.sh, and defines:
#
#   pigeon_NAME_condition        sets REPLY to always, afk or off
#   pigeon_NAME_wants STATE      true when it would send for STATE: STATE is in
#                                its state list and it is configured enough
#   pigeon_NAME_delay            sets REPLY to the settle delay, in seconds
#   pigeon_NAME_send KIND TITLE MESSAGE
#                                sends one notification. KIND is needs-input,
#                                needs-approval, done or error. Returns
#                                non-zero on failure, with PIGEON_SEND_ERROR
#                                saying why.
#
# The core needs no change for a new method: lib/dispatch.sh runs every
# module in lib/methods/.

pigeon_ntfy_condition() {
	REPLY=$CFG_METHOD_NTFY
}

pigeon_ntfy_wants() {
	[ -n "$CFG_NTFY_TOPIC" ] || return 1
	case ",$CFG_NTFY_STATES," in
	*",$1,"*) return 0 ;;
	esac
	return 1
}

pigeon_ntfy_delay() {
	REPLY=$CFG_NTFY_DELAY
}

# pigeon_ntfy_send KIND TITLE MESSAGE: publishes one message as JSON to the
# server's root, built by jq so every field is escaped. The values reach jq
# through its environment, not its argv. curl reads the Authorization header
# from a pipe, never from its command line, where ps would show it. One
# attempt, 10 s at most.
pigeon_ntfy_send() {
	local kind=$1 title=$2 message=$3 priority tag body reply status auth=""
	case $kind in
	needs-input) priority=4 tag=question ;;
	needs-approval) priority=4 tag=lock ;;
	error) priority=4 tag=warning ;;
	*) priority=3 tag=white_check_mark ;;
	esac
	PIGEON_SEND_ERROR=""
	if ! body=$(PIGEON_JQ_TOPIC=$CFG_NTFY_TOPIC PIGEON_JQ_TITLE=$title PIGEON_JQ_MESSAGE=$message \
		PIGEON_JQ_PRIORITY=$priority PIGEON_JQ_TAG=$tag jq -nc \
		'{topic: env.PIGEON_JQ_TOPIC, title: env.PIGEON_JQ_TITLE, message: env.PIGEON_JQ_MESSAGE,
		  priority: (env.PIGEON_JQ_PRIORITY | tonumber), tags: [env.PIGEON_JQ_TAG]}'); then
		PIGEON_SEND_ERROR="jq could not build the message"
		return 1
	fi
	if [ -n "$CFG_NTFY_TOKEN" ]; then
		auth="Authorization: Bearer $CFG_NTFY_TOKEN"
	elif [ -n "$CFG_NTFY_USER" ]; then
		# Encoded by jq from a pipe, so the password reaches no argv.
		auth="Authorization: Basic $(printf '%s:%s' "$CFG_NTFY_USER" "$CFG_NTFY_PASSWORD" | jq -Rrs @base64)"
	fi
	if [ -n "$auth" ]; then
		reply=$(printf '%s' "$body" | curl -sS --proto '=http,https' --max-time 10 \
			-H 'Content-Type: application/json' -H @/dev/fd/3 --data-binary @- \
			-w '\n%{http_code}' "$CFG_NTFY_SERVER/" 3< <(printf '%s\n' "$auth") 2>&1)
	else
		reply=$(printf '%s' "$body" | curl -sS --proto '=http,https' --max-time 10 \
			-H 'Content-Type: application/json' --data-binary @- \
			-w '\n%{http_code}' "$CFG_NTFY_SERVER/" 2>&1)
	fi
	status=${reply##*$'\n'}
	case $status in
	2??) return 0 ;;
	esac
	pigeon_clean_text "${reply%$'\n'*}" 200
	# shellcheck disable=SC2034 # the caller reports it
	PIGEON_SEND_ERROR="HTTP ${status:-?} from $CFG_NTFY_SERVER: $REPLY"
	return 1
}
