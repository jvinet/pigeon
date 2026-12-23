-- Pigeon for maki: tells tmux when the agent in this pane changes state.
--
--   maki event                         Pigeon state
--   (the package loads: a start,       off
--   or /reload)
--   TurnStart                          running
--   SessionStatusChanged: working      running: a turn, /compact, or a
--                                      background task the agent waits on
--   SessionStatusChanged: needs_input  needs-input, waiting on what maki says,
--                                      such as "Permission requested: bash"
--   TurnEnd, TurnError,                done, with the error the turn stopped
--   CompactionDone                     on, once maki is no longer working
--   SessionStatusChanged: idle, with   off (Esc)
--   nothing finished
--   SessionEnd                         off, as maki quits or reloads; for a
--                                      session you close, what the others show
--
-- Measured on maki 0.8.2 (docs/design/pigeon.md, V21 to V25):
--
-- - One maki can have several sessions open. The pane shows the most urgent:
--   needs-input, then running, then an error, then done.
-- - maki counts a session as working while a background task runs, even after
--   the turn ended. A subagent ends, and then wakes the agent, so the pane
--   stays running. A command the model itself started in the background may be
--   a server that never ends, so it holds back no done. A call you moved there
--   (Ctrl+B) mostly ends, but may be a server too, so once you say something
--   more, in any session, it holds back no done either.
-- - A task that you stop wakes no turn, and with another one left, no idle
--   comes either.
-- - No event says that you wrote to a turn while it ran, or started one with
--   only an image. The session's history has both.
-- - maki fires a turn's events as they come, but compares the status once per
--   frame, and then the tasks. A whole turn can fit in a frame, and a status
--   can name a task's work before the task is reported.
-- - Esc sends no TurnEnd, only idle, and not even that beside a task. The
--   history then ends in a marker of maki's.
-- - A compaction or a rewind replaces the history. maki keeps the old one.
--
-- Each change runs this checkout's bin/pigeon, one call at a time, in order. A
-- plugin can't learn maki's pid, but maki starts each job itself, so the pid
-- is $PPID in the sh that execs pigeon. A `maki -p` that maki's bash tool
-- starts loads this package too and inherits TMUX_PANE, but it runs in a new
-- session with no terminal, so Pigeon drops its events.
--
-- Of the history, the package reads who each message is from, what kinds of
-- parts it has, when it came, and whether it is the marker of an Esc or the
-- summary of a compaction. No call carries a word of it, nor of an error's
-- message, which is the server's reply.
--
-- Install: `pigeon install maki` links integrations/maki into maki's package
-- directory. This file keeps to what Lua 5.2 and Luau share, so
-- test/unit.lua runs it without maki.

local getenv = maki.uv.os_getenv

local function is_set(name)
  local value = getenv(name)
  return value ~= nil and value ~= ""
end

-- Outside tmux there is no pane to mark, so nothing is ever run.
if not (is_set("TMUX") and is_set("TMUX_PANE")) then
  return
end

-- This checkout's bin/pigeon. maki names a chunk after its file, with symlinks
-- resolved, so the name leads from the link to the checkout. PIGEON_BIN names
-- another pigeon, for tests.
local function find_pigeon()
  if is_set("PIGEON_BIN") then
    return getenv("PIGEON_BIN")
  end
  local root = debug.info(1, "s"):match("(/.*)/integrations/maki/plugin/pigeon%.lua")
  return root and root .. "/bin/pigeon" or "pigeon"
end

local PIGEON = find_pigeon()
local CALL_TIMEOUT_MS = 5000

-- call runs `pigeon state maki ARGS --pid MAKI` and waits for it to exit. A
-- call that fails is logged by maki, and never reaches the agent.
local function call(args)
  local argv = { "sh", "-c", 'exec "$0" "$@" --pid "$PPID"', PIGEON, "state", "maki" }
  for _, arg in ipairs(args) do
    argv[#argv + 1] = arg
  end
  local job, err = maki.fn.jobstart(argv, { stdout = false, stderr = false })
  local result
  if job then
    result, err = maki.fn.jobwait(job, CALL_TIMEOUT_MS)
    if not result then
      maki.fn.jobstop(job)
    end
  end
  if not result or result.exit_code ~= 0 then
    maki.log.warn("pigeon: " .. table.concat(args, " ") .. ": " .. (err or "exit status " .. result.exit_code))
  end
end

local queue = {}
local lock = maki.async.semaphore(1)

-- drain runs the queued calls. More than one may run at once: each call holds
-- the lock, so they keep their order, and drain returns only once every call
-- queued before it has ended.
local function drain()
  while queue[1] do
    local permit = lock:acquire()
    local args = table.remove(queue, 1)
    if args then
      local ok, err = pcall(call, args)
      if not ok then
        maki.log.warn("pigeon: " .. tostring(err))
      end
    end
    permit:release()
  end
end

-- What maki's sessions are doing, in the order they were first heard of:
--   id       maki's session id
--   working  maki counts it as working: a turn, a compaction or a task
--   wait     what it waits on you for
--   turn     a turn is running
--   since    when that turn started, in epoch milliseconds
--   replaced the newest of its replaced histories that settle has read
--   ended    how its last turn ended: "" when it finished, otherwise the
--            error it stopped on
--   tasks    its background tasks, by id: "subagent", "moved" for a call that
--            you may have moved there, or "server" for one that holds back no
--            done
local sessions = {}

local function session(id)
  for _, s in ipairs(sessions) do
    if s.id == id then
      return s
    end
  end
  local s = { id = id, tasks = {} }
  sessions[#sessions + 1] = s
  return s
end

local function drop(id)
  for i, s in ipairs(sessions) do
    if s.id == id then
      table.remove(sessions, i)
      return
    end
  end
end

-- only_servers: S has background tasks, and the agent waits for none of them.
local function only_servers(s)
  for _, kind in pairs(s.tasks) do
    if kind ~= "server" then
      return false
    end
  end
  return next(s.tasks) ~= nil
end

-- as_table returns VALUE, a part of a call's input, as a table, or an empty one
-- when it is none. An event has the input as the model wrote it, and maki also
-- takes a batch's list, or a call in it, that is a string of JSON.
local function as_table(value)
  if type(value) == "string" then
    value = maki.json.decode(value)
  end
  return type(value) == "table" and value or {}
end

-- mark_servers notes in TASKS each command of call ID that the model itself
-- sent to the background: a bash call, or some of a batch's calls. maki lists a
-- batch as a task, and each call still running in it as another: ID/1, ID/2.
local function mark_servers(tasks, id, tool, input)
  input = as_table(input)
  if tool == "bash" and tostring(input.background):lower():match("^%s*true%s*$") then
    tasks[id] = "server"
  elseif tool == "batch" then
    local calls = as_table(input.tool_calls)
    -- maki takes one call with no list around it.
    for i, c in ipairs(calls.tool and { calls } or calls) do
      c = as_table(c)
      local part, name = id .. "/" .. i, tostring(c.tool):gsub("^functions%.", "")
      -- A call's parameters are in a table of their own, beside its tool, or
      -- some in each.
      mark_servers(tasks, part, name, c)
      mark_servers(tasks, part, name, c.parameters)
      tasks[id] = tasks[id] or tasks[part]
    end
  end
end

-- now is the time, as maki stamps it on a message.
local function now()
  local sec, usec = maki.uv.gettimeofday()
  return sec * 1000 + math.floor(usec / 1000)
end

-- histories lists S's histories, newest first: the current one, then each that
-- a compaction or a rewind replaced.
local function histories(s)
  return maki.session.windows({ session = s.id }) or {}
end

-- newest returns the newest message in S's histories that MATCHES, or nil.
local function newest(s, matches)
  for _, history in ipairs(histories(s)) do
    -- The current one is read from the end, and more each time, because it can
    -- be long. maki parses a replaced one whole, whatever part is asked for.
    local last = history.id == "current" and 8 or nil
    local read
    repeat
      local messages = maki.session.messages({ session = s.id, window = history.id, last = last }) or {}
      read = last == nil or #messages < last
      last = last and last * 8
      for i = #messages, 1, -1 do
        if messages[i].compaction then
          -- What a compaction wrote begins the history: its summary, and
          -- before it a question that has your role. What you said is in the
          -- history it replaced.
          read = true
          break
        elseif matches(messages[i]) then
          return messages[i]
        end
      end
    until read
  end
end

-- rested returns when the last message of S's HISTORY came, if only a session
-- at rest ends in it: maki's marker for an Esc, or the summary of a /compact.
-- After the summary of a compaction inside a turn, maki tells the model to go
-- on.
local function rested(s, history)
  local messages = maki.session.messages({ session = s.id, window = history.id, last = 1 })
  local m = messages and messages[1]
  -- maki shows nothing for a message of its own. You can type the same words.
  local marker = m and m.display_text == "" and m.content[1] and m.content[1].text == "[Cancelled by user]"
  return m and (marker or m.compaction) and m.created_at or nil
end

-- settle ends the turn in S if you stopped it with Esc beside a task, which
-- sends nothing. Then the history came to rest after the turn started, or did
-- before a rewind or a compaction replaced it. Until your message lands, it
-- still ends as the turn before left it.
local function settle(s)
  if not s.turn or not next(s.tasks) then
    return
  end
  local all = histories(s)
  for _, history in ipairs(all) do
    -- maki parses a replaced history whole, so each is read once.
    if history.id == s.replaced then
      break
    end
    local at = rested(s, history)
    if at and at > s.since then
      s.turn = false
    end
  end
  s.replaced = all[2] and all[2].id
end

-- yours: you wrote M, or sent it as an image. What a tool or a task returned,
-- perhaps with an image, and what maki tells the model have your role too.
local function yours(m)
  if m.role ~= "user" or (m.kind or "turn") ~= "turn" or m.display_text == "" then
    return false
  end
  for _, part in ipairs(m.content) do
    if part.type == "tool_result" then
      return false
    end
  end
  return true
end

-- let_go stops the pane from waiting for the calls you moved to the background.
-- BEFORE is a time: a call you moved after it is still waited for.
local function let_go(before)
  for _, s in ipairs(sessions) do
    for id, kind in pairs(s.tasks) do
      if kind == "moved" then
        -- A batch's receipt stands for each call still running in it.
        local call = id:match("^(.*)/%d+$") or id
        local receipt = before and newest(s, function(m)
          for _, moved in ipairs(m.receipts or {}) do
            if moved == call then
              return true
            end
          end
        end)
        if not before or receipt and receipt.created_at <= before then
          s.tasks[id] = "server"
        end
      end
    end
  end
end

-- hear lets go of the calls you moved before you last said something in S,
-- whose turn has ended.
local function hear(s)
  local waits = false
  for _, other in ipairs(sessions) do
    for _, kind in pairs(other.tasks) do
      waits = waits or kind == "moved"
    end
  end
  local said = waits and newest(s, yours)
  if said then
    let_go(said.created_at)
  end
end

-- pane_state returns the state of the whole pane, as `pigeon state` takes it.
local function pane_state()
  local busy, ended
  for _, s in ipairs(sessions) do
    if s.wait then
      return { "needs-input", "--wait", s.wait }
    end
    busy = busy or s.turn or (s.working and not only_servers(s))
    if s.ended and (ended == nil or ended == "") then
      ended = s.ended
    end
  end
  if busy then
    return { "running" }
  elseif ended == nil then
    return { "off" }
  elseif ended == "" then
    return { "done" }
  end
  return { "done", "--error", ended }
end

local shown, active, quitting

-- show sends the pane's state when it changed.
local function show()
  if quitting then
    return
  end
  for _, s in ipairs(sessions) do
    settle(s)
  end
  local args = pane_state()
  local now_active = args[1] == "running" or args[1] == "needs-input"
  if now_active and not active then
    -- New work: how the turns before it ended is no longer news.
    for _, s in ipairs(sessions) do
      s.ended = nil
    end
  end
  active = now_active
  local key = table.concat(args, " ")
  if key ~= shown then
    shown = key
    queue[#queue + 1] = args
    maki.async.spawn(drain)
  end
end

-- quit clears the pane before maki exits, or reloads, perhaps without this
-- package: maki waits for this handler. It fires once per session, and nothing
-- may follow the off.
local function quit()
  if quitting then
    return
  end
  quitting = true
  queue = { { "off" } }
  drain()
end

local function on(event, handler)
  maki.api.create_autocmd(event, {
    callback = function(ev)
      handler(ev.data)
    end,
  })
end

on("TurnStart", function(data)
  local s = session(data.session_id)
  s.turn, s.ended, s.since = true, nil, now()
  -- What was replaced before this turn holds no end of it.
  local replaced = histories(s)[2]
  s.replaced = replaced and replaced.id
  -- The text is empty when a task's result started the turn, or an image did.
  if (data.text or "") ~= "" then
    let_go()
  end
  show()
end)

on("TurnEnd", function(data)
  local s = session(data.session_id)
  s.turn = false
  if data.reason == "finished" then
    s.ended = ""
  elseif data.reason ~= "cancelled" and data.reason ~= "dropped" then
    -- max_tokens, max_turns, max_budget
    s.ended = data.reason
  end
  hear(s)
  show()
end)

on("TurnError", function(data)
  local s = session(data.session_id)
  s.turn, s.ended = false, "error"
  hear(s)
  show()
end)

on("SessionStatusChanged", function(data)
  local s = session(data.session_id)
  s.working = data.status == "working"
  s.wait = data.status == "needs_input" and (data.attention or "") or nil
  if data.status == "idle" then
    -- No turn runs, and no task.
    s.turn, s.tasks = false, {}
  end
  show()
end)

on("CompactionDone", function(data)
  local s = session(data.session_id)
  -- /compact is no turn. A compaction inside a turn ends nothing.
  settle(s)
  if not s.turn then
    if not active then
      -- Beside a server maki's status says nothing of it, nor does it of one
      -- shorter than a frame. It is work all the same, and Pigeon drops a done
      -- that follows another.
      s.turn, s.since = true, now()
      show()
      s.turn = false
    end
    s.ended = ""
    show()
  end
end)

on("ToolDone", function(data)
  -- Now, not when maki reports the task: its status can come first.
  mark_servers(session(data.session_id).tasks, data.tool_id, data.tool, data.input)
end)

on("TaskStatusChanged", function(data)
  local s = session(data.session_id)
  if data.status == "working" then
    -- maki names the plugin of each call in the background. Only a subagent
    -- that already ran in the turn comes without one, and if you move it there
    -- later, maki doesn't report it again.
    s.tasks[data.id] = s.tasks[data.id] or ((data.plugin or "task") == "task" and "subagent" or "moved")
    show()
    return
  end
  -- Its end shows nothing: the turn it wakes, or idle, follows.
  s.tasks[data.id] = nil
  if data.status == "cancelled" then
    -- You stopped it, so no turn follows, and idle comes, before or after
    -- this, only when no other task runs. Pigeon drops a done while a hangman
    -- request waits, and this may have been one, so the state is sent even if
    -- it was before.
    shown = nil
    if next(s.tasks) or not s.working then
      show()
    end
  end
end)

on("SessionEnd", function(data)
  if data.reason == "shutdown" or data.reason == "completed" or data.reason == "reload" then
    quit()
  else
    drop(data.session_id)
    show()
  end
end)

show()
