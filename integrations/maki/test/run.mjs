// End-to-end test of integrations/maki in a real maki, each in a pane of a
// private tmux server. `pigeon install maki` links the package into a private
// data directory, this checkout's bin/pigeon takes its calls, and a stub in
// this process plays the model, so nothing reaches a real one.
//
// Pigeon's debug log has every change of a pane's state, in order, so a case
// compares the whole sequence and can't miss one. Each step waits for a state
// (a logged change, a text on maki's screen), never for an interval.
//
//   node integrations/maki/test/run.mjs     (make test-maki runs it)
//
// MAKI_BIN names the maki binary (default: maki on PATH).
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../..");
const makiBin = process.env.MAKI_BIN || "maki";
// They bound a broken build; no verdict depends on them.
const CASE_DEADLINE_MS = 30_000;
const EXIT_DEADLINE_MS = 5_000;

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "pigeon-maki-test-"));
const mkdir = (name) => {
	const dir = path.join(tmp, name);
	fs.mkdirSync(dir);
	return dir;
};
const work = mkdir("work");
const log = path.join(tmp, "pigeon.log");

// What the stub says after a tool call, and in an error, which no call to
// Pigeon may repeat.
const READ_IT = "read the result";
const SECRET = "the server's own words";

// How a model may write a call that starts a command in the background. maki
// takes each, and hands a package what the model wrote. Each has a maki of its
// own below: beside another server, a pane left on running would look like the
// start of the next turn.
const quick = { tool: "bash", parameters: { command: "true", description: "a call that ends" } };
const SHAPES = {
	server: (bash) => ["bash", { ...bash, background: true }],
	"server-flag-as-text": (bash) => ["bash", { ...bash, background: "True" }],
	batch: (bash) => ["batch", { tool_calls: [quick, { tool: "bash", parameters: { ...bash, background: true } }] }],
	"batch-flag-beside": (bash) => ["batch", { tool_calls: [quick, { tool: "bash", background: true, parameters: bash }] }],
	"batch-prefix": (bash) => ["batch", { tool_calls: [quick, { tool: "functions.bash", ...bash, background: true }] }],
	"batch-list-as-text": (bash) => ["batch", { tool_calls: JSON.stringify([quick, { tool: "bash", ...bash, background: true }]) }],
	"batch-call-as-text": (bash) => ["batch", { tool_calls: [quick, JSON.stringify({ tool: "bash", ...bash, background: true })] }],
	"batch-no-list": (bash) => ["batch", { tool_calls: { tool: "bash", ...bash, background: true } }],
};

/**
 * The model. The last line of the last user message says what it does:
 *   bash CMD     asks for a bash call
 *   SHAPE CMD    asks for one in the background, written as SHAPES has it
 *   subagent     asks for a subagent in the background, and goes on once the
 *                test calls resume()
 *   delegate     asks for a subagent in the turn
 *   delegates    asks for two of them, in a batch
 *   hold         starts a reply, and never ends it
 *   fail STATUS  refuses the request
 * It replies to anything else, and to a tool's result, with a line of text. A
 * subagent says that it is looking, and ends once the test calls answer().
 */
let calls = 0;
let paused;
const SUBAGENT = "the subagent's prompt";
const LOOKING = "looking";
const subagent = { description: "the stub's subagent", prompt: SUBAGENT };
const SUBAGENTS = {
	subagent: ["task", { ...subagent, background: true }],
	delegate: ["task", subagent],
	delegates: ["batch", { tool_calls: [{ tool: "task", parameters: subagent }, { tool: "task", parameters: subagent }] }],
};
let answer, answered, resume;
const model = http.createServer((req, res) => {
	let body = "";
	req.on("data", (d) => (body += d));
	req.on("end", async () => {
		await paused;
		const json = (o) => res.setHeader("content-type", "application/json").end(JSON.stringify(o));
		if (req.url.startsWith("/v1/models")) return json({ object: "list", data: [{ id: "stub", object: "model" }] });
		// maki attaches an image only for a model that takes one.
		if (req.url.startsWith("/props")) return json({ n_ctx: 128_000, modalities: { vision: true } });
		if (!req.url.startsWith("/v1/chat/completions")) return res.writeHead(404).end("{}");
		const { messages } = JSON.parse(body);
		const text = (c) => (typeof c === "string" ? c : (c ?? []).map((p) => p.text ?? "").join("\n"));
		const said = text(messages.findLast((m) => m.role === "user")?.content).trim().split("\n").pop().trim();
		const afterTool = messages.at(-1).role === "tool";
		const [, verb, arg] = (!afterTool && /^([a-z-]+) ?(.*)$/.exec(said)) || [];
		if (verb === "fail") {
			res.statusCode = Number(arg);
			return json({ error: { message: SECRET, type: "invalid_request_error" } });
		}
		res.setHeader("content-type", "text/event-stream");
		const send = (delta, finish_reason = null) =>
			res.write(`data: ${JSON.stringify({ choices: [{ index: 0, delta, finish_reason }] })}\n\n`);
		if (verb === "hold") return send({ role: "assistant", content: "holding" });
		if (said.endsWith(SUBAGENT)) {
			send({ role: "assistant", content: LOOKING });
			await answered;
		}
		if (verb === "bash" || Object.hasOwn(SUBAGENTS, verb) || Object.hasOwn(SHAPES, verb)) {
			const bash = { command: arg, description: `the stub's ${verb}` };
			const [name, args] =
				verb === "bash" ? ["bash", bash]
				: SUBAGENTS[verb] ?? SHAPES[verb](bash);
			const call = { index: 0, id: `call_${++calls}`, type: "function" };
			send({ role: "assistant", tool_calls: [{ ...call, function: { name, arguments: JSON.stringify(args) } }] });
			send({}, "tool_calls");
		} else {
			send({ role: "assistant", content: afterTool ? READ_IT : "a reply" });
			send({}, "stop");
		}
		if (verb === "subagent") resume = pause();
		res.end("data: [DONE]\n\n");
	});
});
await new Promise((resolve) => model.listen(0, "127.0.0.1", resolve));

/**
 * Makes the model wait before it replies, until the function this returns is
 * called. maki compares its status once per frame, so on a busy machine a
 * status that lasts no longer than a stub takes to reply may never show.
 */
const pause = () => {
	let resume;
	paused = new Promise((resolve) => (resume = resolve));
	return resume;
};

const env = {
	PATH: process.env.PATH,
	LANG: "en_US.UTF-8",
	TERM: "xterm-256color",
	SHELL: "/bin/sh",
	HOME: mkdir("home"),
	XDG_CONFIG_HOME: mkdir("config"),
	XDG_DATA_HOME: mkdir("data"),
	XDG_STATE_HOME: mkdir("state"),
	XDG_CACHE_HOME: mkdir("cache"),
	LLAMA_CPP_HOST: `http://127.0.0.1:${model.address().port}`,
	// Whatever else maki asks for ends at a proxy that nobody runs.
	HTTP_PROXY: "http://127.0.0.1:9",
	HTTPS_PROXY: "http://127.0.0.1:9",
	NO_PROXY: "127.0.0.1",
	PIGEON_LOG: log,
	PIGEON_DEBUG: "1",
	PIGEON_CONFIG: path.join(tmp, "no-config"),
};
const run = (file, ...args) => execFileSync(file, args, { env, cwd: work, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
const tmux = (...args) => run("tmux", "-u", "-S", path.join(tmp, "tmux"), ...args).trimEnd();

process.on("exit", () => {
	try {
		tmux("kill-server");
	} catch {
		// It never started.
	}
	fs.rmSync(tmp, { recursive: true, force: true, maxRetries: 5 });
});
for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => process.exit(1));

const pigeon = (...args) => run(path.join(repo, "bin/pigeon"), ...args);
const logLines = () => (fs.existsSync(log) ? fs.readFileSync(log, "utf8").split("\n") : []);

/** A maki in a pane of its own, and the changes of state the case expects of it. */
class Maki {
	want = [];
	deadline = Date.now() + CASE_DEADLINE_MS;

	constructor(...args) {
		// The pane still shows what an agent that was killed left there.
		this.pane = tmux(
			...["new-window", "-P", "-F", "#{pane_id}", "-c", work, makiBin, "-m", "llama-cpp/stub", ...args],
			...[";", "set-option", "-p", "@pigeon-state", "running", ";", "set-option", "-p", "@pigeon-agent", "killed"],
		);
	}

	get(format) {
		return tmux("display-message", "-p", "-t", this.pane, format);
	}

	screen() {
		return tmux("capture-pane", "-p", "-t", this.pane);
	}

	/** Every change of the pane's state so far, as `state` or `state (text)`. */
	changes() {
		return logLines().flatMap((line) => {
			const [, state, pane, text] = / maki ([a-z-]+): pane (%\d+), was \S*( \(.*\))?$/.exec(line) ?? [];
			return pane === this.pane ? [state + (text ?? "")] : [];
		});
	}

	compare(got) {
		if (got.join() !== this.want.join()) throw new Error(`the pane's states: ${got.join(", ")}\n      expected: ${this.want.join(", ")}`);
	}

	async until(ready) {
		while (!ready()) {
			if (Date.now() > this.deadline) {
				this.hangs = true;
				throw new Error(`out of time; the pane's states: ${this.changes().join(", ")}`);
			}
			await new Promise((resolve) => setTimeout(resolve, 20));
		}
	}

	/** Waits for the changes that the last step must cause. */
	async turns(...changes) {
		this.want.push(...changes);
		await this.until(() => this.changes().length >= this.want.length);
		this.compare(this.changes().slice(0, this.want.length));
	}

	async shows(text) {
		await this.until(() => this.screen().includes(text));
	}

	key(...keys) {
		tmux("send-keys", "-t", this.pane, ...keys);
	}

	say(text) {
		tmux("send-keys", "-t", this.pane, "-l", text);
		this.key("Enter");
	}

	/** Waits until the package has loaded and maki takes keys. */
	async ready() {
		await this.turns("off");
		await this.shows("[BUILD]");
	}

	/** Waits until maki counts N tasks in the background. */
	async tasks(n) {
		await this.until(() => new RegExp(` ${n} tasks? Ctrl`).test(this.screen()));
	}

	/**
	 * Has the model make the call that ASK is for, and moves it to the
	 * background, as you would, once maki shows SIGN. maki then counts TASKS.
	 * TYPING is a message you send before the turn goes on.
	 */
	async move(ask, { sign = "ctrl+b background", tasks = 1, typing } = {}) {
		const replies = () => this.screen().split(READ_IT).length;
		const before = replies();
		this.say(ask);
		await this.shows("ctrl+b background");
		await this.shows(sign);
		// A model takes far longer than a frame to reply. On a busy machine the
		// stub doesn't, and the turn then ends before maki reports the task.
		const resume = pause();
		this.key("C-b");
		await this.tasks(tasks);
		if (typing) {
			this.say(typing);
			await this.shows("╭ Queue");
		}
		resume();
		await this.until(() => replies() > before);
	}

	/** Opens a second session, and turns to it. */
	async newSession() {
		this.key("C-p");
		await this.shows("Ctrl+N");
		this.key("C-n");
		await this.until(() => !/Ctrl\+N|holding|Cancelled|read the result|a reply/.test(this.screen()));
	}

	/** Stops the turn with Esc, once maki shows that it runs, and waits until its history says so. */
	async stopTurn() {
		// Two in one read are one Esc to maki.
		this.key("Escape");
		await this.shows("esc again to stop");
		this.key("Escape");
		await this.shows("Cancelled");
	}

	/** Rewinds to before your last message, with Esc twice once no turn runs. */
	async rewind() {
		this.key("Escape");
		await this.shows("esc again to rewind");
		this.key("Escape");
		// The picker opens on your last message.
		await this.shows("Enter rewind");
		this.key("Enter");
		await this.until(() => !/Enter rewind|holding/.test(this.screen()));
	}

	/** Runs /compact, until maki shows that it is over. */
	async compact() {
		this.say("/compact");
		await this.shows("Compacted in");
	}

	/** Attaches an image to the input, by pasting the path of its file. */
	async attach(file) {
		await this.until(() => {
			const screen = this.screen();
			if (/\d images?/.test(screen)) return true;
			// maki may not have asked yet whether the model takes one.
			if (!screen.includes("Reading ")) tmux("set-buffer", file, ";", "paste-buffer", "-p", "-t", this.pane);
		});
	}

	/** Stops the task that the model started with VERB, in /tasks. */
	async stop(verb) {
		this.say("/tasks");
		await this.shows("● Main");
		// The filter hides every row but the task's, which is then the one chosen.
		tmux("send-keys", "-t", this.pane, "-l", `stub's ${verb}`);
		await this.shows(`❯ stub's ${verb}`);
		this.key("C-s");
		await this.shows("Finished");
		// The first Escape clears the filter, the second closes the list.
		this.key("Escape");
		await this.shows("● Main");
		this.key("Escape");
		await this.until(() => !this.screen().includes("● Main"));
	}

	/** Reloads maki, until its new packages have loaded and it takes keys. */
	async reload() {
		const before = loads();
		this.say("/reload");
		await this.until(() => loads() > before);
		// Enter counts only once maki has read what came before it.
		tmux("send-keys", "-t", this.pane, "-l", "x");
		await this.shows("❯ x");
		this.key("BSpace");
	}

	async quit() {
		this.key("C-c", "C-c");
		await this.until(() => this.get("#{pane_dead}") === "1");
	}

	/** Once maki is gone, the pane must be clear, and every state expected. */
	async quitsClean() {
		await this.quit();
		if (this.want.at(-1) !== "off") this.want.push("off");
		this.compare(this.changes());
		const left = this.get("#{@pigeon-state}#{@pigeon-agent}#{@pigeon-wait}");
		if (left) throw new Error(`the pane still holds: ${left}`);
	}
}

// A server. It ends with the test's directory, if maki leaves it running.
const SERVE = "while [ -e serve ]; do sleep 0.1; done";
fs.writeFileSync(path.join(work, "serve"), "");
// A command whose hangman client waits, once the file ask is there. It names
// the client in the file client, and outlives it.
fs.writeFileSync(
	path.join(work, "request.sh"),
	`until [ -e ask ]; do sleep 0.1; done
sh -c '${SERVE}' &
echo $! >client
HANGMAN_PID=$! HANGMAN_REQUEST_CODE=E2EX '${repo}/bin/pigeon' hook hangman wait
wait
${SERVE}
`,
);
// The smallest PNG there is: one clear pixel.
const IMAGE = path.join(work, "pixel.png");
fs.writeFileSync(
	IMAGE,
	Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==", "base64"),
);
const runs = (pid) => {
	try {
		return process.kill(pid, 0);
	} catch {
		return false;
	}
};

// A package that says when maki has loaded its packages, at a start or a /reload.
const probe = path.join(env.XDG_DATA_HOME, "maki/site/pack/test/start/loads");
fs.mkdirSync(path.join(probe, "plugin"), { recursive: true });
fs.writeFileSync(path.join(probe, "plugin.toml"), "[permissions]\nrun = true\n");
fs.writeFileSync(path.join(probe, "plugin/loads.lua"), `maki.async.spawn(function()
  maki.fn.jobwait(maki.fn.jobstart({ "sh", "-c", "echo loaded >>loads" }))
end)
`);
const loads = () => (fs.existsSync(path.join(work, "loads")) ? fs.readFileSync(path.join(work, "loads"), "utf8").split("\n").length : 0);

const cases = [
	{
		name: "a turn: what a killed agent left is cleared, then running, done, and off once maki is gone",
		async play(maki) {
			await maki.ready();
			maki.say("hello");
			await maki.turns("running", "done");
		},
	},
	{
		name: "a prompt on the command line is a turn as well",
		args: ["hello"],
		async play(maki) {
			await maki.turns("off", "running", "done");
		},
	},
	{
		name: "a permission prompt: needs-input with maki's words, then running",
		async play(maki) {
			await maki.ready();
			maki.say("bash echo hi");
			await maki.turns("running", "needs-input (Permission requested: bash)");
			const resume = pause();
			maki.key("y");
			await maki.turns("running");
			resume();
			await maki.turns("done");
		},
	},
	{
		name: "Esc: off, not done; then a request the server refuses: done, with an error",
		async play(maki) {
			await maki.ready();
			maki.say("hold");
			await maki.shows("holding");
			await maki.turns("running");
			// Two in one read are one Esc to maki.
			maki.key("Escape");
			await maki.shows("esc again to stop");
			maki.key("Escape");
			await maki.turns("off");
			maki.say("fail 400");
			await maki.turns("running", "done (error)");
		},
	},
	...Object.keys(SHAPES).map((verb) => ({
		name: `a server that the model started in the background, written as ${verb}: each turn still ends in done`,
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			maki.say(`${verb} ${SERVE}`);
			await maki.turns("running", "done");
			maki.say("hello");
			await maki.turns("running", "done");
		},
	})),
	{
		name: "a call moved to the background: running until maki has read its result",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			await maki.move("bash until [ -e go ]; do sleep 0.1; done");
			fs.writeFileSync(path.join(work, "go"), "");
			// The turn that the result woke, not the one before it.
			await maki.shows("a reply");
			await maki.turns("running", "done");
		},
	},
	{
		name: "a server you moved to the background: each turn you start after it ends in done, or in its error",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			await maki.move(`bash ${SERVE}`);
			await maki.turns("running");
			maki.say("hello");
			await maki.turns("done");
			maki.say("fail 400");
			await maki.turns("running", "done (error)");
		},
	},
	{
		name: "a server you moved to the background in one session: a turn in another ends in done",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			await maki.move(`bash ${SERVE}`);
			await maki.newSession();
			maki.say("hello");
			await maki.turns("running", "done");
		},
	},
	{
		name: "a message you type in the turn that you move a server in: done, once maki has answered it",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			await maki.move(`bash ${SERVE}`, { typing: "hello" });
			await maki.shows("a reply");
			await maki.turns("running", "done");
		},
	},
	{
		name: "an image you send with no text, beside a server you moved: done",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			await maki.move(`bash ${SERVE}`);
			await maki.turns("running");
			await maki.attach(IMAGE);
			maki.key("Enter");
			await maki.turns("done");
		},
	},
	{
		name: "a turn you start beside a background subagent: running until maki has read the subagent's answer",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			maki.say("subagent");
			// As for a call that you move: the turn goes on once maki has the task.
			await maki.tasks(1);
			resume();
			await maki.shows(READ_IT);
			maki.say("hello");
			await maki.shows("a reply");
			answer();
			await maki.until(() => maki.screen().split("a reply").length > 2);
			await maki.turns("running", "done");
		},
	},
	...[
		["delegate", 1, "a subagent"],
		["delegates", 2, "a batch of two subagents"],
	].map(([verb, tasks, what]) => ({
		name: `a turn you start beside ${what} that you moved to the background: running until maki has read each answer`,
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			// maki reports one that has said something without its plugin.
			await maki.move(verb, { sign: LOOKING, tasks });
			maki.say("hello");
			await maki.shows("a reply");
			answer();
			await maki.until(() => !/ tasks? Ctrl/.test(maki.screen()));
			await maki.turns("running", "done");
		},
	})),
	{
		name: "an image you send with no text after a /compact, beside a server you moved before it: done",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			await maki.move(`bash ${SERVE}`);
			await maki.turns("running");
			await maki.compact();
			await maki.attach(IMAGE);
			maki.key("Enter");
			await maki.turns("done");
		},
	},
	{
		name: "Esc in a turn beside a server: the turns of another session still end in done, or in their error",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			maki.say(`server ${SERVE}`);
			await maki.turns("running", "done");
			maki.say("hold");
			await maki.shows("holding");
			await maki.turns("running");
			await maki.stopTurn();
			await maki.newSession();
			maki.say("hello");
			await maki.turns("done");
			maki.say("fail 400");
			await maki.turns("running", "done (error)");
		},
	},
	{
		name: "Esc in a turn beside a server, then a rewind: the turns of another session still end in done",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			maki.say(`server ${SERVE}`);
			await maki.turns("running", "done");
			maki.say("hold");
			await maki.shows("holding");
			await maki.turns("running");
			await maki.stopTurn();
			await maki.rewind();
			await maki.newSession();
			maki.say("hello");
			await maki.turns("done");
			maki.say("fail 400");
			await maki.turns("running", "done (error)");
		},
	},
	{
		name: "Esc in a turn beside a server, then /compact: done, as after any /compact",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			maki.say(`server ${SERVE}`);
			await maki.turns("running", "done");
			maki.say("hold");
			await maki.shows("holding");
			await maki.turns("running");
			await maki.stopTurn();
			maki.say("/compact");
			await maki.turns("done");
			maki.say("hello");
			await maki.turns("running", "done");
		},
	},
	{
		name: "a turn after an Esc beside a server: running until it ends",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			maki.say(`server ${SERVE}`);
			await maki.turns("running", "done");
			maki.say("hold");
			await maki.shows("holding");
			await maki.turns("running");
			await maki.stopTurn();
			maki.say("bash echo hi");
			await maki.until(() => maki.screen().split(READ_IT).length > 2);
			await maki.turns("done");
		},
	},
	{
		name: "a moved call that you stop, beside a server: done, though it wakes no turn",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			maki.say(`server ${SERVE}`);
			await maki.turns("running", "done");
			await maki.move(`bash ${SERVE}`, { tasks: 2 });
			await maki.turns("running");
			await maki.stop("bash");
			await maki.turns("done");
		},
	},
	{
		name: "a task that you stop: the done that Pigeon held back for the task's hangman request",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			maki.say("server exec sh request.sh");
			await maki.turns("running", "done");
			fs.writeFileSync(path.join(work, "ask"), "");
			await maki.until(() => maki.get("#{@pigeon-hold}"));
			maki.say("hello");
			await maki.turns("running");
			await maki.until(() => logLines().some((l) => l.includes(`maki done: pane ${maki.pane} holds hangman request`)));
			// maki kills the client as it reports the stop, and either may come
			// first for Pigeon. Here the client is gone before.
			const client = Number(fs.readFileSync(path.join(work, "client"), "utf8"));
			process.kill(client, "SIGKILL");
			await maki.until(() => !runs(client));
			await maki.stop("server");
			await maki.turns("done");
		},
	},
	{
		name: "/compact: running, then done, though maki counts it as no turn",
		async play(maki) {
			await maki.ready();
			maki.say("hello");
			await maki.turns("running", "done");
			const resume = pause();
			maki.say("/compact");
			await maki.turns("running");
			resume();
			await maki.turns("done");
		},
	},
	{
		name: "/compact beside a server, whose status says nothing: running, then done, all the same",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			maki.say(`server ${SERVE}`);
			await maki.turns("running", "done");
			maki.say("/compact");
			await maki.turns("running", "done");
		},
	},
	{
		name: "two sessions: the one that waits on you, then the one that works",
		async play(maki) {
			await maki.ready();
			maki.say("hold");
			await maki.shows("holding");
			await maki.newSession();
			maki.say("bash echo hi");
			await maki.turns("running", "needs-input (Permission requested: bash)");
			maki.key("y");
			await maki.shows(READ_IT);
			await maki.turns("running");
		},
	},
	{
		name: "a maki -p that the agent's bash tool runs is dropped",
		args: ["--yolo"],
		async play(maki) {
			await maki.ready();
			maki.say(`bash '${makiBin}' -m llama-cpp/stub -p hello`);
			await maki.turns("running", "done");
			const dropped = logLines().filter((l) => l.includes(`does not own pane ${maki.pane}'s terminal`));
			if (!dropped.length) throw new Error("the child's events never came");
		},
	},
	{
		name: "/reload: off, and the new load follows the next turn",
		async play(maki) {
			await maki.ready();
			maki.say("hello");
			await maki.turns("running", "done");
			await maki.reload();
			await maki.turns("off");
			maki.say("hello");
			await maki.turns("running", "done");
		},
	},
	{
		name: "/reload once Pigeon is uninstalled: off, and no turn shows after it",
		async play(maki) {
			await maki.ready();
			maki.say("hello");
			await maki.turns("running", "done");
			pigeon("uninstall", "maki");
			try {
				await maki.reload();
				await maki.turns("off");
				maki.say("hello");
				await maki.until(() => maki.screen().split("a reply").length > 2);
			} finally {
				pigeon("install", "maki");
			}
		},
	},
];

console.log(run(makiBin, "--version").trim());
tmux("-f", "/dev/null", "new-session", "-d", "-x", "120", "-y", "40", "cat", ";", "set-option", "-g", "remain-on-exit", "on");
pigeon("install", "maki");

let passed = 0;
for (const c of cases) {
	paused = undefined;
	answered = new Promise((resolve) => (answer = resolve));
	const maki = new Maki(...(c.args ?? []));
	let problem;
	try {
		await c.play(maki);
		await maki.quitsClean();
		if (logLines().some((l) => l.includes(SECRET))) problem = "Pigeon was told the server's words";
	} catch (err) {
		problem = `${err?.message ?? err}\n${maki.screen().replace(/\n+/g, "\n").replace(/^/gm, "      | ")}`;
		// A maki that quits by itself leaves no call to Pigeon behind.
		maki.deadline = Date.now() + EXIT_DEADLINE_MS;
		if (maki.get("#{pane_dead}") !== "1") await maki.quit().catch(() => {});
	}
	console.log(`${problem ? "FAIL" : "ok  "}  ${c.name}`);
	if (problem) console.log(`      ${problem}`);
	else passed++;
	if (maki.hangs) {
		console.log("      the cases after this one did not run");
		break;
	}
}
console.log(passed < cases.length ? `${passed} of ${cases.length} cases passed` : `${passed} cases passed`);
process.exit(passed < cases.length ? 1 : 0);
