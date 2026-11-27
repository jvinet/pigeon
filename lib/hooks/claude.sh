# shellcheck shell=bash
# `pigeon hook claude`: maps a Claude Code hook payload, read from stdin, to a
# state. integrations/claude/hooks.json registers it for each event below, as
# a synchronous hook, so events reach tmux in order.
#
#   SessionStart, SessionEnd                     off
#   UserPromptSubmit                             running
#   PreToolUse: AskUserQuestion, ExitPlanMode    needs-input
#   PermissionRequest                            needs-input, as soon as a dialog opens
#   Notification: permission_prompt              needs-input; a fallback, about 6 s later
#   Notification: elicitation_dialog, _url_      needs-input: MCP input
#   Notification: idle_prompt                    off, if still running or needs-input
#   PostToolUse, PostToolUseFailure              running: back to work after an answer
#   Stop                                         done, unless the agent waits on a
#                                                Bash call moved to the background
#   StopFailure                                  done, with the error type
#
# Measured on Claude Code 2.1.332 (docs/design/pigeon.md, V1): AskUserQuestion
# and ExitPlanMode fire PermissionRequest as well as PreToolUse, so the wait
# comes from the tool, not the event, and the second event is no transition.
# Pressing Esc fires nothing at all, not even after you approved a command, so
# idle_prompt, about 60 s later, clears needs-input as well as running. It
# never clears done, which waits for your visit.
#
# A Bash call that reaches its timeout is moved to the background (V8): its
# PostToolUse carries backgroundTaskId and timedOutAfterMs, the agent ends its
# turn while the command runs, and Claude Code wakes it when the command ends.
# So the pane records the task's id in @pigeon-bg, and a Stop whose
# background_tasks still runs a recorded task is not done. A task the agent
# started in the background itself (run_in_background, whose PostToolUse has
# no timedOutAfterMs) may be a server that never ends, so its Stop is done.

# One jq call reads every field the mapping needs. Free text could hold the
# '|' that separates them, so it is replaced, except in the question header,
# which goes last. last_assistant_message and the prompt are never read. A
# task id keeps only the characters an id has, so it holds no separator.
PIGEON_CLAUDE_JQ='
def text: if . == null then "" else tostring | gsub("[|\n\r]"; " ") end;
def id: if . == null then "" else tostring | gsub("[^A-Za-z0-9_.-]"; "") end;
[(.hook_event_name | text), (.tool_name | text), (.notification_type | text),
 (.error | text),
 (if (.tool_response | type) == "object" and .tool_response.timedOutAfterMs != null
  then .tool_response.backgroundTaskId else null end | id),
 ([.background_tasks | if type == "array" then .[] else empty end | objects
   | select(.status == "running") | .id | id] | join(" ")),
 ((try .tool_input.questions[0].header catch null) | if . == null then "" else tostring end)]
| join("|")'

# pigeon_hook_claude: `pigeon hook claude`. Runs in event mode.
pigeon_hook_claude() {
	local reply event tool ntype error moved running header state="" text="" from="" keep=""
	if ! command -v jq >/dev/null 2>&1; then
		pigeon_log error "claude hook: jq is not installed, so no payload can be read"
		return 0
	fi
	if ! reply=$(jq -r "$PIGEON_CLAUDE_JQ" 2>/dev/null) || [ -z "$reply" ]; then
		pigeon_log error "claude hook: stdin was not a hook payload"
		return 0
	fi
	pigeon_fields "$reply" 7
	event=${PIGEON_FIELDS[0]}
	tool=${PIGEON_FIELDS[1]}
	ntype=${PIGEON_FIELDS[2]}
	error=${PIGEON_FIELDS[3]}
	moved=${PIGEON_FIELDS[4]}
	running=${PIGEON_FIELDS[5]}
	header=${PIGEON_FIELDS[6]}

	case $event in
	SessionStart | SessionEnd) state=off ;;
	UserPromptSubmit | PostToolUse | PostToolUseFailure)
		state=running
		if [ -n "$moved" ] && pigeon_in_tmux; then
			# Rare, so the extra call never touches the hot path.
			tmux set-option -p -a -t "$TMUX_PANE" @pigeon-bg " $moved" 2>/dev/null
			pigeon_debug "claude $event: Bash call moved to the background as task $moved"
		fi
		;;
	PreToolUse)
		case $tool in
		AskUserQuestion | ExitPlanMode) state=needs-input ;;
		*)
			pigeon_debug "claude PreToolUse for $tool: not a dialog; ignored"
			return 0
			;;
		esac
		;;
	PermissionRequest) state=needs-input ;;
	Notification)
		case $ntype in
		permission_prompt)
			# It names no tool: keep the wait PermissionRequest gave, if any.
			state=needs-input text=permission keep=1
			;;
		elicitation_dialog | elicitation_url_dialog) state=needs-input text="MCP input" ;;
		idle_prompt) state=off from="running needs-input" ;;
		*)
			pigeon_debug "claude Notification $ntype: ignored"
			return 0
			;;
		esac
		;;
	Stop)
		state=done
		if [ -n "$running" ] && pigeon_claude_awaits_moved "$running"; then
			pigeon_debug "claude Stop: the agent waits on background task $REPLY, moved there at its Bash timeout; not done"
			return 0
		fi
		;;
	StopFailure) state=done text=${error:-unknown} ;;
	"")
		pigeon_log error "claude hook: the payload names no hook_event_name"
		return 0
		;;
	*)
		pigeon_debug "claude $event: ignored"
		return 0
		;;
	esac

	if [ "$state" = needs-input ] && [ -z "$text" ]; then
		case $tool in
		AskUserQuestion) text="question${header:+: $header}" ;;
		ExitPlanMode) text="plan approval" ;;
		*) text="$tool permission" ;;
		esac
	fi
	pigeon_clean_text "$text"
	# Claude Code exports CLAUDE_PID, its own pid, to its hooks.
	pigeon_transition claude "$state" "$REPLY" "$from" "$keep" "${CLAUDE_PID:-$PPID}"
}

# pigeon_claude_awaits_moved RUNNING: true when one of the background tasks
# RUNNING names (the Stop's, space-separated) is a Bash call the pane recorded
# as moved to the background, with REPLY set to those tasks. It also drops
# the recorded tasks that no longer run, so @pigeon-bg stays short. One read,
# and a write only when the record changes; a Stop with no background task
# running pays neither.
pigeon_claude_awaits_moved() {
	local recorded id still=""
	REPLY=""
	pigeon_in_tmux || return 1
	recorded=$(tmux display-message -p -t "$TMUX_PANE" '#{@pigeon-bg}' 2>/dev/null)
	[ -n "$recorded" ] || return 1
	for id in $1; do
		case " $recorded " in
		*" $id "*) still="$still $id" ;;
		esac
	done
	if [ "$still" != "$recorded" ]; then
		if [ -n "$still" ]; then
			tmux set-option -p -t "$TMUX_PANE" @pigeon-bg "$still" 2>/dev/null
		else
			tmux set-option -p -u -t "$TMUX_PANE" @pigeon-bg 2>/dev/null
		fi
	fi
	REPLY=${still# }
	[ -n "$still" ]
}
