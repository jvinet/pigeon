-- Unit tests of integrations/maki/plugin/pigeon.lua against a fake maki, with
-- the events measured on maki 0.8.2. No maki and no tmux: maki.fn.jobstart
-- records each call, and the test ends it. Handlers and tasks are coroutines,
-- as in maki, resumed in a fixed order, so nothing waits for time.
--
--   lua integrations/maki/test/unit.lua     (make test-maki; Lua 5.2 or newer)

local dir = (arg[0]:match("(.*)/") or ".") .. "/.."
local CHUNK = '[string "/opt/pigeon/integrations/maki/plugin/pigeon.lua"]'
local PIGEON = "/opt/pigeon/bin/pigeon"
local TMUX = { TMUX = "/tmp/x,1,0", TMUX_PANE = "%3" }
-- What maki hands the plugin and no call may carry.
local PROMPT, SECRET = "the words of a prompt", "the server's reply"
-- What maki leaves in a session's history when you stop a turn with Esc.
local MARKER = "[Cancelled by user]"
-- What maki.json.decode makes of a string: plain Lua has no JSON of its own.
local JSON = {
  ["[]"] = {},
  ["7"] = 7,
  ['{"tool":"bash","background":true}'] = { tool = "bash", background = true },
  ['[{"tool":"bash","background":true}]'] = { { tool = "bash", background = true } },
}

-- start loads the plugin into a fake maki, and returns the test's hold on it.
--   env     maki's environment
--   chunk   the name maki gives the plugin's chunk
--   broken  what maki.fn.jobstart does instead of starting a call
local function start(opts)
  opts = opts or {}
  local t = { calls = {}, log = {}, handlers = {}, reads = {} }
  local tasks = {}
  -- Of each session: its current history, and those it replaced, oldest first.
  local histories, replaced, unsaved, clock = {}, {}, {}, 1798049000000

  -- wait parks the running task until READY returns true.
  local function wait(ready)
    while not ready() do
      coroutine.yield(ready)
    end
  end

  local function spawn(fn)
    local task = { co = coroutine.create(fn) }
    tasks[#tasks + 1] = task
    return task
  end

  -- run resumes the first task that can go on, until none can.
  local function run()
    local i = 1
    while tasks[i] do
      local task = tasks[i]
      if task.ready and not task.ready() then
        i = i + 1
      else
        local ok, ready = coroutine.resume(task.co)
        assert(ok, ready)
        task.ready = ready
        if coroutine.status(task.co) == "dead" then
          task.finished = true
          table.remove(tasks, i)
        end
        i = 1
      end
    end
  end

  local maki = {
    uv = {
      os_getenv = function(name)
        return (opts.env or TMUX)[name]
      end,
      gettimeofday = function()
        return math.floor(clock / 1000), clock % 1000 * 1000
      end,
    },
    json = {
      decode = function(text)
        if JSON[text] == nil then
          return nil, "not JSON"
        end
        return JSON[text]
      end,
    },
    session = {
      -- It parks the handler that asks, as maki's does.
      messages = function(o)
        wait(function()
          return true
        end)
        local window = o.window or "current"
        t.reads[#t.reads + 1] = window .. ":" .. (o.last or "all")
        local all = histories[o.session]
        if window ~= "current" then
          all = replaced[o.session][tonumber(window)]
        end
        if not all then
          return nil, "session not found"
        end
        local newest = {}
        for i = math.max(1, #all - (o.last or #all) + 1), #all do
          newest[#newest + 1] = all[i]
        end
        return newest
      end,
      windows = function(o)
        wait(function()
          return true
        end)
        if not histories[o.session] then
          return nil, "session not found"
        end
        local all = { { id = "current", kind = "current" } }
        for i = #(replaced[o.session] or {}), 1, -1 do
          all[#all + 1] = { id = tostring(i), kind = "unknown" }
        end
        return all
      end,
    },
    log = {
      warn = function(message)
        t.log[#t.log + 1] = message
      end,
    },
    api = {
      create_autocmd = function(event, o)
        t.handlers[event] = o.callback
      end,
    },
    async = {
      spawn = spawn,
      semaphore = function(free)
        return {
          acquire = function()
            wait(function()
              return free > 0
            end)
            free = free - 1
            return {
              release = function()
                free = free + 1
              end,
            }
          end,
        }
      end,
    },
    fn = {
      jobstart = function(argv, o)
        if opts.broken and #t.log == 0 then
          return opts.broken()
        end
        t.calls[#t.calls + 1] = { argv = argv, opts = o }
        return #t.calls
      end,
      jobwait = function(id)
        local job = t.calls[id]
        wait(function()
          return job.ended
        end)
        if job.ended == "timeout" then
          return nil, "jobwait: timed out"
        end
        return { exit_code = job.ended }
      end,
      jobstop = function(id)
        t.calls[id].stopped = true
      end,
    },
  }
  local globals = {
    maki = maki,
    debug = {
      info = function()
        return opts.chunk or CHUNK
      end,
    },
  }
  assert(loadfile(dir .. "/plugin/pigeon.lua", "t", setmetatable(globals, { __index = _G })))()
  run()

  -- finish ends the call that runs, with an exit status or "timeout".
  function t.finish(how)
    for _, job in ipairs(t.calls) do
      if job.ended == nil then
        job.ended = how or 0
        run()
        return true
      end
    end
  end

  -- states ends every call in turn, and returns what each one said.
  function t.states()
    while t.finish() do
    end
    local out = {}
    for i, job in ipairs(t.calls) do
      out[i] = table.concat(job.argv, " ", 7)
    end
    return table.concat(out, ", ")
  end

  -- fire runs an event's handler, as maki does, and returns its task.
  function t.fire(event, id, data)
    data = data or {}
    data.session_id = id
    local task = spawn(function()
      t.handlers[event]({ event = event, data = data })
    end)
    run()
    return task
  end

  function t.status(id, status, attention)
    t.fire("SessionStatusChanged", id, { status = status, attention = attention, title = PROMPT, focused = true })
  end

  -- lands adds a message to a session's history, each a moment after the last.
  function t.lands(id, message)
    histories[id] = histories[id] or {}
    clock = clock + 1
    message.created_at = clock
    table.insert(histories[id], message)
  end

  -- says is a message of yours, and hidden one of maki's own to the model,
  -- which maki doesn't show.
  function t.says(id, text)
    t.lands(id, { role = "user", content = { { type = "text", text = text or PROMPT } } })
  end

  function t.hidden(id, text)
    t.lands(id, { role = "user", display_text = "", content = { { type = "text", text = text } } })
  end

  function t.replies(id)
    t.lands(id, { role = "assistant", content = { { type = "text", text = SECRET } } })
  end

  -- returned is what a tool call returned: a text, an image, or a receipt for
  -- CALL, which moved to the background.
  function t.returned(id, o)
    t.lands(id, { role = "assistant", content = { { type = "tool_use" } } })
    t.lands(id, {
      role = "user",
      content = { { type = "tool_result", content = SECRET }, o.image and { type = "image" } },
      receipts = o.call and { "call_0", o.call },
    })
  end

  -- replaces puts HISTORY in place of a session's own. maki lists the old one
  -- once it is saved.
  local function replaces(id, history)
    unsaved[#unsaved + 1] = { id = id, history = histories[id] }
    histories[id] = history
  end

  function t.saves()
    for _, old in ipairs(unsaved) do
      replaced[old.id] = replaced[old.id] or {}
      table.insert(replaced[old.id], old.history)
    end
    unsaved = {}
  end

  -- rewinds leaves the first KEEP messages of a session's history.
  function t.rewinds(id, keep)
    local kept = {}
    for i = 1, keep do
      kept[i] = histories[id][i]
    end
    replaces(id, kept)
    t.saves()
  end

  -- compacts puts a summary in place of a session's history. After it comes
  -- NUDGE, if any: maki's word to go on, inside a turn, or the instructions
  -- that your config adds. The old history is saved only after the event.
  function t.compacts(id, nudge)
    replaces(id, {})
    t.says(id, "What did we do so far?")
    t.lands(id, { role = "assistant", compaction = { len = 2 }, content = { { type = "text", text = SECRET } } })
    if nudge then
      t.hidden(id, nudge)
    end
    t.fire("CompactionDone", id, { summary = SECRET })
    t.saves()
  end

  -- Your message lands only after maki fired the event.
  function t.turn_starts(id)
    t.fire("TurnStart", id, { text = PROMPT })
    t.says(id)
  end

  -- image_starts is the start of a turn that you sent as an image, with no text.
  function t.image_starts(id)
    t.fire("TurnStart", id, { text = "" })
    t.lands(id, { role = "user", content = { { type = "image" } } })
  end

  -- wakes is the start of a turn that a background task's result woke.
  function t.wakes(id)
    t.fire("TurnStart", id, { text = "" })
    t.lands(id, { role = "user", kind = "observation", content = { { type = "text", text = SECRET } } })
  end

  function t.turn_ends(id, reason)
    t.replies(id)
    t.fire("TurnEnd", id, { reason = reason or "finished", num_turns = 1 })
  end

  -- escapes is an Esc in a turn beside a background task: no event.
  function t.escapes(id)
    t.replies(id)
    t.hidden(id, MARKER)
  end

  -- turn is a whole turn, in the order maki reports one.
  function t.turn(id, reason)
    t.status(id, "working")
    t.turn_starts(id)
    t.turn_ends(id, reason)
    t.status(id, "idle")
  end

  function t.tool_done(id, call, tool, input)
    t.fire("ToolDone", id, { tool = tool, tool_id = call, input = input })
  end

  -- background starts tool call CALL as a background task. ASKED: the model
  -- asked for it; otherwise the call was moved there.
  function t.background(id, call, tool, asked)
    t.tool_done(id, call, tool, { command = PROMPT, background = asked or nil })
    t.returned(id, { call = call })
    t.task(id, call, tool, "working")
  end

  function t.task(id, call, tool, status)
    t.fire("TaskStatusChanged", id, { id = call, name = PROMPT, plugin = tool, status = status })
  end

  return t
end

local function expect(got, want)
  if got ~= want then
    error(("got  %s\n      want %s"):format(tostring(got), tostring(want)), 2)
  end
end

local A, B = "session-a", "session-b"
local cases = {}
local function case(name, run)
  cases[#cases + 1] = { name = name, run = run }
end

case("a turn: off at load, running, then done", function()
  local t = start()
  t.turn(A)
  expect(t.states(), "off, running, done")
end)

case("a call is `pigeon state maki STATE --pid MAKI`, with no output to read", function()
  local t = start()
  expect(#t.calls, 1)
  local call = t.calls[1]
  expect(table.concat(call.argv, "|"), 'sh|-c|exec "$0" "$@" --pid "$PPID"|' .. PIGEON .. "|state|maki|off")
  expect(call.opts.stdout, false)
  expect(call.opts.stderr, false)
end)

case("a prompt: needs-input with maki's own words, then running", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.status(A, "needs_input", "Permission requested: bash")
  t.status(A, "needs_input", "Question requested")
  t.status(A, "working")
  t.turn_ends(A)
  t.status(A, "idle")
  expect(
    t.states(),
    "off, running, needs-input --wait Permission requested: bash, "
      .. "needs-input --wait Question requested, running, done"
  )
end)

case("calls run one at a time, in order, and no handler waits for them", function()
  local t = start()
  local tasks = {
    t.fire("SessionStatusChanged", A, { status = "working" }),
    t.fire("SessionStatusChanged", A, { status = "needs_input", attention = "Plan ready" }),
    t.fire("SessionStatusChanged", A, { status = "idle" }),
  }
  for _, task in ipairs(tasks) do
    expect(task.finished, true)
  end
  for n = 1, 4 do
    expect(#t.calls, n)
    t.finish()
  end
  expect(t.states(), "off, running, needs-input --wait Plan ready, off")
end)

case("Esc sends idle and no TurnEnd: off, not done", function()
  local t = start()
  t.turn(A)
  t.status(A, "working")
  t.turn_starts(A)
  t.status(A, "idle")
  expect(t.states(), "off, running, done, running, off")
end)

case("a turn that was cancelled, or refused by a plugin: off", function()
  for _, reason in ipairs({ "cancelled", "dropped" }) do
    local t = start()
    t.turn(A, reason)
    expect(t.states(), "off, running, off")
  end
end)

case("a turn that stopped on a limit or an error: done, with the kind of error", function()
  local t = start()
  t.turn(A, "max_tokens")
  t.status(A, "working")
  t.turn_starts(A)
  t.fire("TurnError", A, { message = "API error (400): " .. SECRET })
  t.status(A, "idle")
  expect(t.states(), "off, running, done --error max_tokens, running, done --error error")
end)

case("/compact is no turn: running, then done; off when it fails or Esc stops it, even after a done", function()
  local t = start()
  t.status(A, "working")
  t.fire("CompactionDone", A, { summary = SECRET })
  t.status(A, "idle")
  expect(t.states(), "off, running, done")
  t.status(A, "working")
  t.status(A, "idle")
  expect(t.states(), "off, running, done, running, off")
  -- One that is over before maki's next frame gets no status.
  t.fire("CompactionDone", A, { summary = SECRET })
  expect(t.states(), "off, running, done, running, off, running, done")
end)

case("/compact beside a server: running, then done, which Pigeon would drop after another done", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", true)
  t.turn_ends(A)
  t.compacts(A)
  expect(t.states(), "off, running, done, running, done")
  -- While another session works, it changes nothing.
  t.turn_starts(B)
  t.compacts(A)
  expect(t.states(), "off, running, done, running, done, running")
end)

case("a compaction inside a turn ends nothing", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.fire("CompactionDone", A, { summary = SECRET })
  expect(t.states(), "off, running")
  t.status(A, "idle")
  expect(t.states(), "off, running, off")
end)

case("a call moved to the background (Ctrl+B): running until the turn it wakes is over", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", false)
  t.turn_ends(A)
  expect(t.states(), "off, running")
  t.task(A, "call_1", "bash", "done")
  t.wakes(A)
  t.turn_ends(A)
  t.status(A, "idle")
  expect(t.states(), "off, running, done")
end)

case("a turn you start beside a call you moved: done, or its error; a turn that a result woke waits on", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", false)
  t.background(A, "call_2", "bash", false)
  t.turn_ends(A)
  t.task(A, "call_2", "bash", "done")
  t.wakes(A)
  t.turn_ends(A)
  expect(t.states(), "off, running")
  t.turn_starts(A)
  t.turn_ends(A)
  expect(t.states(), "off, running, done")
  t.turn_starts(A)
  t.fire("TurnError", A, { message = SECRET })
  expect(t.states(), "off, running, done, running, done --error error")
  -- One you move later is waited for, as the first was.
  t.turn_starts(A)
  t.background(A, "call_3", "bash", false)
  t.turn_ends(A)
  expect(t.states(), "off, running, done, running, done --error error, running")
end)

case("a turn you start in another session than the call you moved: done", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", false)
  t.turn_ends(A)
  t.turn(B)
  expect(t.states(), "off, running, done")
end)

case("a turn you start beside a background subagent: running until its result is in, as it always ends", function()
  for _, asked in ipairs({ true, false }) do
    local t = start()
    t.status(A, "working")
    t.turn_starts(A)
    if not asked then
      -- It ran in the turn until you moved it, and maki reports it only then,
      -- without its plugin.
      t.task(A, "call_1", nil, "working")
      t.tool_done(A, "call_1", "task", {})
      t.returned(A, { call = "call_1" })
    else
      t.background(A, "call_1", "task", asked)
    end
    t.turn_ends(A)
    t.turn_starts(A)
    t.turn_ends(A)
    t.turn(B)
    expect(t.states(), "off, running")
    t.task(A, "call_1", "task", "done")
    t.wakes(A)
    t.turn_ends(A)
    t.status(A, "idle")
    expect(t.states(), "off, running, done")
  end
end)

case("a message you type while the turn that you move a call in runs: done, once maki has answered it", function()
  for name, on_end in pairs({
    done = function(t)
      t.turn_ends(A)
    end,
    ["done --error error"] = function(t)
      t.fire("TurnError", A, { message = SECRET })
    end,
  }) do
    local t = start()
    t.status(A, "working")
    t.turn_starts(A)
    t.background(A, "call_1", "bash", false)
    t.says(A)
    on_end(t)
    expect(t.states(), "off, running, " .. name)
  end
end)

case("a turn you start with only an image: done beside each call you moved before it, in any session", function()
  for _, id in ipairs({ A, B }) do
    local t = start()
    t.status(A, "working")
    t.turn_starts(A)
    t.background(A, "call_1", "bash", false)
    t.turn_ends(A)
    t.image_starts(id)
    expect(t.states(), "off, running")
    t.turn_ends(id)
    expect(t.states(), "off, running, done")
  end
end)

case("a batch you moved before your last message: done, though maki lists its calls as well", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.tool_done(A, "call_1", "batch", { tool_calls = { { tool = "bash" }, { tool = "bash" } } })
  t.returned(A, { call = "call_1" })
  t.task(A, "call_1", "batch", "working")
  t.task(A, "call_1/2", "bash", "working")
  t.says(A)
  t.turn_ends(A)
  expect(t.states(), "off, running, done")
end)

case("a call you moved after your last message, or none of yours: running", function()
  local after = {
    ["nothing"] = function() end,
    ["what a tool returned"] = function(t)
      t.returned(A, {})
    end,
    ["an image that a tool returned"] = function(t)
      t.returned(A, { image = true })
    end,
    ["a nudge from maki"] = function(t)
      t.hidden(A, "go on")
    end,
    ["another task's result"] = function(t)
      t.lands(A, { role = "user", kind = "observation", content = { { type = "text", text = SECRET } } })
    end,
    ["a compaction's question and its summary"] = function(t)
      t.compacts(A, "go on")
    end,
  }
  for name, land in pairs(after) do
    local t = start()
    t.status(A, "working")
    t.turn_starts(A)
    t.says(A)
    t.background(A, "call_1", "bash", false)
    land(t)
    t.turn_ends(A)
    expect(name .. ": " .. t.states(), name .. ": off, running")
  end
end)

case("of two calls you moved, the one after your last message is waited for", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", false)
  t.says(A)
  t.background(A, "call_2", "bash", false)
  t.turn_ends(A)
  expect(t.states(), "off, running")
  t.task(A, "call_2", "bash", "done")
  t.wakes(A)
  t.turn_ends(A)
  expect(t.states(), "off, running, done")
end)

case("your last message is found however long the turn went on after it, and read for only when needed", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", false)
  t.says(A)
  for _ = 1, 50 do
    t.returned(A, {})
  end
  t.turn_ends(A)
  expect(t.states(), "off, running, done")
  -- With no call to wait for, only the end of the history is read.
  t.reads = {}
  t.turn_starts(A)
  t.turn_ends(A)
  for _, read in ipairs(t.reads) do
    expect(read, "current:1")
  end
end)

case("after a compaction, an image you send alone: done beside a call you moved before it, in any session", function()
  for _, id in ipairs({ A, B }) do
    local t = start()
    t.status(A, "working")
    t.turn_starts(A)
    t.background(A, "call_1", "bash", false)
    t.turn_ends(A)
    t.compacts(A)
    t.compacts(A)
    t.image_starts(id)
    expect(t.states(), "off, running")
    t.turn_ends(id)
    expect(t.states(), "off, running, done")
  end
end)

case("a message you type in the turn that you move a call in, then a compaction in that turn: done", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", false)
  t.says(A)
  t.replies(A)
  t.compacts(A, "go on")
  t.turn_ends(A)
  expect(t.states(), "off, running, done")
end)

case("Esc in a turn beside a task: the turns of another session show done, or their error", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", true)
  t.turn_ends(A)
  t.turn_starts(A)
  t.escapes(A)
  expect(t.states(), "off, running, done, running")
  t.turn(B)
  expect(t.states(), "off, running, done, running, done")
  t.turn_starts(B)
  t.fire("TurnError", B, { message = SECRET })
  expect(t.states(), "off, running, done, running, done, running, done --error error")
  -- A turn that runs in the first session still counts.
  t.turn_starts(A)
  t.turn(B)
  expect(t.states(), "off, running, done, running, done, running, done --error error, running")
end)

case("Esc in a turn beside a task, while another session's turn runs: that turn's end is done", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", true)
  t.turn_starts(B)
  t.escapes(A)
  t.turn_ends(B)
  expect(t.states(), "off, running, done")
end)

case("a turn that starts after an Esc runs, though the history still ends in the Esc", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", true)
  t.escapes(A)
  -- maki fires TurnStart before your message lands.
  t.fire("TurnStart", A, { text = PROMPT })
  t.status(B, "working")
  t.status(B, "idle")
  expect(t.states(), "off, running")
  -- Another Esc, before the message did.
  t.hidden(A, MARKER)
  t.turn(B)
  expect(t.states(), "off, running, done")
end)

case("Esc in a turn beside a task, then a rewind: another session's turn still ends in done", function()
  -- What is left ends in a reply, or in the Esc of an earlier turn.
  for _, escaped in ipairs({ false, true }) do
    local t = start()
    t.status(A, "working")
    t.turn_starts(A)
    t.background(A, "call_1", "bash", true)
    if escaped then
      t.escapes(A)
    else
      t.turn_ends(A)
    end
    local kept = escaped and 5 or 4
    t.turn_starts(A)
    t.escapes(A)
    t.rewinds(A, kept)
    t.turn(B)
    expect(t.states(), escaped and "off, running, done" or "off, running, done, running, done")
  end
end)

case("a turn that starts after an Esc and a rewind runs, even if maki saves the old history late", function()
  for _, late in ipairs({ false, true }) do
    local t = start()
    t.status(A, "working")
    t.turn_starts(A)
    t.background(A, "call_1", "bash", true)
    t.turn_ends(A)
    t.turn_starts(A)
    t.escapes(A)
    local saves = t.saves
    if late then
      t.saves = function() end
    end
    t.rewinds(A, 4)
    t.turn_starts(A)
    saves()
    t.turn(B)
    expect(t.states(), "off, running, done, running")
    -- maki reads a replaced history from disk, so the package does it once.
    local reads = 0
    for _, read in ipairs(t.reads) do
      reads = reads + (read == "1:1" and 1 or 0)
    end
    expect(reads, late and 1 or 0)
  end
end)

case("Esc in a turn beside a task, then /compact: done, and the next turn runs", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", true)
  t.turn_ends(A)
  t.turn_starts(A)
  t.escapes(A)
  t.compacts(A)
  expect(t.states(), "off, running, done, running, done")
  -- The history still ends in the summary.
  t.fire("TurnStart", A, { text = PROMPT })
  t.turn(B)
  expect(t.states(), "off, running, done, running, done, running")
end)

case("Esc beside a task, then a /compact that your instructions follow: another session's turn ends in done", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", true)
  t.turn_ends(A)
  t.turn_starts(A)
  t.escapes(A)
  -- So the history looks like one that was compacted inside a turn.
  t.compacts(A, "read plan.md again")
  expect(t.states(), "off, running, done, running")
  t.turn(B)
  expect(t.states(), "off, running, done, running, done")
end)

case("a compaction inside a turn beside a task ends nothing", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", true)
  t.compacts(A, "go on")
  t.turn(B)
  expect(t.states(), "off, running")
  t.turn_ends(A)
  expect(t.states(), "off, running, done")
end)

case("neither your own message in the marker's words nor another that maki hides is an Esc", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", true)
  t.says(A, MARKER)
  t.turn(B)
  expect(t.states(), "off, running")
  t.hidden(A, "go on")
  t.turn(B)
  expect(t.states(), "off, running")
end)

case("Esc in a turn you start in another session than the call you moved: the done that the call held back", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", false)
  t.turn_ends(A)
  expect(t.states(), "off, running")
  t.status(B, "working")
  t.turn_starts(B)
  t.status(B, "idle")
  expect(t.states(), "off, running, done")
end)

case("a background subagent: running until its result is in, even when the model asked for it", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "task", true)
  t.turn_ends(A)
  t.status(A, "needs_input", "Permission requested: bash")
  t.status(A, "working")
  expect(t.states(), "off, running, needs-input --wait Permission requested: bash, running")
end)

case("a command the model started in the background may be a server: each turn's end is done", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", true)
  t.turn_ends(A)
  expect(t.states(), "off, running, done")
  -- maki stays at working from here on, so only the turns tell.
  t.turn_starts(A)
  t.turn_ends(A)
  expect(t.states(), "off, running, done, running, done")
  -- It ends, and wakes the agent.
  t.task(A, "call_1", "bash", "error")
  t.wakes(A)
  t.turn_ends(A)
  t.status(A, "idle")
  expect(t.states(), "off, running, done, running, done, running, done")
end)

case("a task you stop by hand: how the turn ended again, as Pigeon drops a done that a hangman request holds", function()
  -- maki compares the status before the tasks, so idle can come first.
  for _, idle_first in ipairs({ false, true }) do
    local t = start()
    t.status(A, "working")
    t.turn_starts(A)
    t.background(A, "call_1", "bash", true)
    t.turn_ends(A)
    if idle_first then
      t.status(A, "idle")
    end
    t.task(A, "call_1", "bash", "cancelled")
    if not idle_first then
      t.status(A, "idle")
    end
    expect(t.states(), "off, running, done, done")
  end
end)

case("a moved call you stop beside a server: done, though neither a turn nor idle follows", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", true)
  t.background(A, "call_2", "bash", false)
  t.turn_ends(A)
  expect(t.states(), "off, running")
  t.task(A, "call_2", "bash", "cancelled")
  expect(t.states(), "off, running, done")
end)

case("a server beside a call the agent waits on: running until that call is over", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", true)
  t.background(A, "call_2", "bash", false)
  t.turn_ends(A)
  expect(t.states(), "off, running")
  t.task(A, "call_2", "bash", "done")
  t.wakes(A)
  t.turn_ends(A)
  expect(t.states(), "off, running, done")
end)

case("a turn that starts a server between two of maki's frames: done, and nothing after it", function()
  -- maki fires a turn's events as they come, and compares the status, then
  -- the tasks, once per frame. On a busy machine a whole turn fits in one.
  local t = start()
  t.turn_starts(A)
  t.tool_done(A, "call_1", "bash", { background = true })
  t.turn_ends(A)
  t.status(A, "working")
  t.task(A, "call_1", "bash", "working")
  expect(t.states(), "off, running, done")
end)

case("a call moved to the background in a turn's last frame, beside a server: running", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.background(A, "call_1", "bash", true)
  t.tool_done(A, "call_2", "bash", {})
  t.turn_ends(A)
  t.task(A, "call_2", "bash", "working")
  expect(t.states(), "off, running, done, running")
end)

case("a background call that maki ran in the foreground is no server once maki is idle", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.tool_done(A, "call_1", "bash", { background = true })
  t.turn_ends(A)
  t.status(A, "idle")
  expect(t.states(), "off, running, done")
  t.status(A, "working")
  expect(t.states(), "off, running, done, running")
end)

case("a server in a batch: each turn's end is done, once nothing else in the batch runs", function()
  -- maki lists the batch as a task, and each call still running in it as
  -- another. Models write a call in either shape.
  for _, server in ipairs({
    { tool = "bash", parameters = { command = PROMPT, background = true } },
    { tool = "bash", command = PROMPT, background = true },
  }) do
    local t = start()
    t.status(A, "working")
    t.turn_starts(A)
    t.tool_done(A, "call_1", "batch", { tool_calls = { { tool = "bash", command = PROMPT }, server } })
    t.turn_ends(A)
    t.task(A, "call_1", "batch", "working")
    t.task(A, "call_1/2", "bash", "working")
    expect(t.states(), "off, running, done")
    -- A subagent in it is a task of its own, which the agent waits for.
    t.task(A, "call_9", "task", "working")
    expect(t.states(), "off, running, done, running")
  end
end)

case("a server in each shape that maki takes: the turn's end is done", function()
  local call = { tool = "bash", background = true }
  for i, shape in ipairs({
    { "bash", { background = "true" } },
    { "bash", { background = " True " } },
    { "batch", { tool_calls = '[{"tool":"bash","background":true}]' } },
    { "batch", { tool_calls = { '{"tool":"bash","background":true}' } } },
    { "batch", { tool_calls = call } },
    { "batch", { tool_calls = { { tool = "functions.bash", background = true } } } },
    { "batch", { tool_calls = { { tool = "bash", background = true, parameters = { command = PROMPT } } } } },
  }) do
    local t = start()
    t.status(A, "working")
    t.turn_starts(A)
    t.tool_done(A, "call_1", shape[1], shape[2])
    t.task(A, "call_1", shape[1], "working")
    if shape[1] == "batch" then
      t.task(A, "call_1/1", "bash", "working")
    end
    t.turn_ends(A)
    expect(i .. ": " .. t.states(), i .. ": off, running, done")
  end
end)

case("a moved call that said no to the background: running", function()
  for _, no in ipairs({ false, "false", "not true", 1 }) do
    local t = start()
    t.status(A, "working")
    t.turn_starts(A)
    t.tool_done(A, "call_1", "bash", { background = no })
    t.task(A, "call_1", "bash", "working")
    t.turn_ends(A)
    expect(t.states(), "off, running")
  end
end)

case("a batch with no server in it: running until its result is in", function()
  local t = start()
  t.status(A, "working")
  t.turn_starts(A)
  t.tool_done(A, "call_1", "batch", {
    tool_calls = { { tool = "task", parameters = { background = true } }, { tool = "bash", parameters = {} } },
  })
  t.task(A, "call_1", "batch", "working")
  t.task(A, "call_1/2", "bash", "working")
  t.turn_ends(A)
  expect(t.states(), "off, running")
end)

case("a call whose input is missing or malformed: nothing to see", function()
  local t = start()
  t.tool_done(A, "call_1", "bash", nil)
  t.tool_done(A, "call_2", "batch", {})
  t.tool_done(A, "call_3", "batch", { tool_calls = "[]" })
  t.tool_done(A, "call_4", "batch", { tool_calls = { "bash", 7, {}, "7" } })
  t.tool_done(A, "call_5", "batch", { tool_calls = { { tool = "bash", parameters = "no JSON" } } })
  t.tool_done(A, "call_6", "bash", "no JSON")
  expect(t.states(), "off")
end)

case("several sessions: needs-input beats running, which beats an error, which beats done", function()
  local t = start()
  for _, id in ipairs({ A, B }) do
    t.status(id, "working")
    t.turn_starts(id)
  end
  t.fire("TurnError", A, { message = SECRET })
  t.status(A, "idle")
  expect(t.states(), "off, running")
  t.status(B, "needs_input", "Question requested")
  t.status(B, "working")
  t.turn_ends(B)
  t.status(B, "idle")
  expect(t.states(), "off, running, needs-input --wait Question requested, running, done --error error")
end)

case("an error beats a done, whichever session it is in", function()
  for _, id in ipairs({ A, B }) do
    local t = start()
    for _, each in ipairs({ A, B }) do
      t.status(each, "working")
      t.turn_starts(each)
    end
    for _, each in ipairs({ A, B }) do
      if each == id then
        t.fire("TurnError", each, { message = SECRET })
      else
        t.turn_ends(each)
      end
      t.status(each, "idle")
    end
    expect(t.states(), "off, running, done --error error")
  end
end)

case("two sessions that wait: the first one's words, then the other's", function()
  local t = start()
  t.status(A, "working")
  t.status(B, "needs_input", "Question requested")
  t.status(A, "needs_input", "Permission requested: bash")
  t.status(A, "working")
  t.status(B, "working")
  expect(
    t.states(),
    "off, running, needs-input --wait Question requested, needs-input --wait Permission requested: bash, "
      .. "needs-input --wait Question requested, running"
  )
end)

case("new work forgets how the turns before it ended", function()
  local t = start()
  t.turn(A, "max_tokens")
  t.turn(B)
  expect(t.states(), "off, running, done --error max_tokens, running, done")
  -- A second try in the same session, while another one keeps the pane busy.
  t.status(B, "working")
  t.turn(A, "max_tokens")
  t.status(A, "working")
  t.turn_starts(A)
  t.status(A, "idle")
  t.status(B, "idle")
  expect(t.states(), "off, running, done --error max_tokens, running, done, running, off")
end)

case("a session that is closed or replaced no longer counts", function()
  for _, reason in ipairs({ "delete", "reset", "load" }) do
    local t = start()
    t.turn(A)
    t.fire("SessionEnd", A, { reason = reason })
    expect(t.states(), "off, running, done, off")
    t.status(A, "working")
    t.status(B, "working")
    t.fire("SessionEnd", A, { reason = reason })
    expect(t.states(), "off, running, done, off, running")
    t.fire("SessionEnd", B, { reason = reason })
    expect(t.states(), "off, running, done, off, running, off")
  end
end)

case("quitting: off is last, sent once the call in flight ends, and maki waits for it", function()
  -- A headless maki -p ends with completed. After a /reload, the next load may
  -- be without this package.
  for _, reason in ipairs({ "shutdown", "completed", "reload" }) do
    local t = start()
    t.finish()
    t.status(A, "working")
    t.status(A, "needs_input", "Plan ready")
    expect(#t.calls, 2)
    local quitting = t.fire("SessionEnd", A, { reason = reason, deadline_ms = 1999 })
    expect(#t.calls, 2)
    t.finish()
    expect(#t.calls, 3)
    expect(quitting.finished, nil)
    t.finish()
    expect(quitting.finished, true)
    -- Each open session ends, and nothing may follow the off: not even a
    -- change that would show.
    t.fire("SessionEnd", B, { reason = reason, deadline_ms = 1979 })
    t.status(A, "working")
    expect(t.states(), "off, running, off")
  end
end)

case("a call that hangs is stopped, one that fails is logged, and the next goes ahead", function()
  local t = start()
  t.status(A, "working")
  t.status(A, "idle")
  t.finish("timeout")
  expect(t.calls[1].stopped, true)
  expect(t.log[1], "pigeon: off: jobwait: timed out")
  t.finish(127)
  expect(t.calls[2].stopped, nil)
  expect(t.log[2], "pigeon: running: exit status 127")
  t.finish(0)
  expect(#t.log, 2)
  expect(t.states(), "off, running, off")
end)

case("a call maki can't start is logged, and the next goes ahead", function()
  local broken = {
    ["pigeon: off: No such file or directory"] = function()
      return nil, "No such file or directory"
    end,
    ["pigeon: jobstart raised"] = function()
      error("jobstart raised", 0)
    end,
  }
  for logged, how in pairs(broken) do
    local t = start({ broken = how })
    t.status(A, "working")
    expect(t.log[1], logged)
    expect(t.states(), "running")
  end
end)

case("outside tmux nothing is registered, and nothing runs", function()
  for _, env in ipairs({ {}, { TMUX = "/tmp/x,1,0" }, { TMUX_PANE = "%3" }, { TMUX = "", TMUX_PANE = "%3" } }) do
    local t = start({ env = env })
    expect(#t.calls, 0)
    expect(next(t.handlers), nil)
  end
end)

case("bin/pigeon is this checkout's, from the chunk's name; PIGEON_BIN names another", function()
  local function bin(opts)
    return start(opts).calls[1].argv[4]
  end
  expect(bin(), PIGEON)
  expect(bin({ chunk = "@/a b/pigeon-x/integrations/maki/plugin/pigeon.lua" }), "/a b/pigeon-x/bin/pigeon")
  expect(bin({ chunk = '[string "pigeon.lua"]' }), "pigeon")
  expect(bin({ env = { TMUX = "x", TMUX_PANE = "%3", PIGEON_BIN = "/stub" } }), "/stub")
end)

case("plugin.toml asks for the maki it was measured on, the permissions the plugin uses, and no more", function()
  local asked, section = {}, ""
  for line in io.lines(dir .. "/plugin.toml") do
    section = line:match("^%[(.*)%]$") or section
    local key, value = line:match("^([%w_]+) = (.+)$")
    if key then
      asked[#asked + 1] = section .. "." .. key .. "=" .. value
    end
  end
  table.sort(asked)
  expect(
    table.concat(asked, " "),
    '.min_maki_version="0.8.2" permissions.env=true permissions.run=true permissions.session_read=true'
  )
end)

local failed = 0
for _, c in ipairs(cases) do
  local started = {}
  local real = start
  -- Whatever a case checks, no call it made may carry a text maki handed over.
  start = function(opts)
    local t = real(opts)
    started[#started + 1] = t
    return t
  end
  local ok, err = pcall(c.run)
  start = real
  for _, t in ipairs(started) do
    for _, call in ipairs(t.calls) do
      local said = table.concat(call.argv, " ")
      if ok and (said:find(PROMPT, 1, true) or said:find(SECRET, 1, true)) then
        ok, err = false, "a call carries text from maki: " .. said
      end
    end
  end
  print((ok and "ok  " or "FAIL") .. "  " .. c.name)
  if not ok then
    print("      " .. tostring(err))
    failed = failed + 1
  end
end
print(failed > 0 and ("%d of %d cases failed"):format(failed, #cases) or ("%d cases passed"):format(#cases))
os.exit(failed == 0)
