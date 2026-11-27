// Unit tests of integrations/pi/pigeon.ts against a fake Pi API: what each
// event runs, and that the calls keep their order however long one takes.
// No Pi, no tmux: pi.exec is a fake that records each call and returns a
// promise the test settles. Node runs the .ts directly (type stripping).
//
//   node integrations/pi/test/unit.mjs     (make test-pi runs it)
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, "../../..");
const extensionUrl = pathToFileURL(path.join(repo, "integrations/pi/pigeon.ts")).href;
let loads = 0;

/** Loads a fresh copy of the extension with ENV set, into a fake Pi. */
async function load(env = { TMUX: "/tmp/tmux-test,1,0", TMUX_PANE: "%7", PIGEON_BIN: "/stub/pigeon" }) {
	const saved = {};
	for (const k of ["TMUX", "TMUX_PANE", "PIGEON_BIN"]) {
		saved[k] = process.env[k];
		if (env[k] === undefined) delete process.env[k];
		else process.env[k] = env[k];
	}
	try {
		// A new URL is a new module instance, so module-level constants are read again.
		const mod = await import(`${extensionUrl}?load=${++loads}`);
		const handlers = new Map();
		const calls = [];
		const pi = {
			on: (event, fn) => handlers.set(event, fn),
			exec: (cmd, args) => new Promise((resolve, reject) => calls.push({ cmd, args, resolve, reject })),
		};
		mod.default(pi);
		const emit = (event, payload = {}, idle = true) => handlers.get(event)?.({ type: event, ...payload }, { isIdle: () => idle });
		return { handlers, calls, emit };
	} finally {
		for (const [k, v] of Object.entries(saved)) {
			if (v === undefined) delete process.env[k];
			else process.env[k] = v;
		}
	}
}

/** Lets every pending promise callback run. */
const settle = () => new Promise((r) => setImmediate(r));

/** The state argument of call i. */
const stateOf = (c) => c.args.slice(2).join(" ").replace(` --pid ${process.pid}`, "");

const cases = [
	{
		name: "each event runs `pigeon state pi STATE --pid <Pi's pid>`, in order",
		async run() {
			const t = await load();
			const want = [
				["session_start", {}, true, "off"],
				["agent_start", {}, false, "running"],
				["ui_prompt_start", { kind: "confirm", reason: "ui_prompt" }, false, "needs-input --wait confirm dialog"],
				["ui_prompt_end", { kind: "confirm", reason: "ui_prompt" }, false, "running"],
				["agent_settled", { aborted: false }, true, "done"],
				["session_shutdown", { reason: "quit" }, true, "off"],
			];
			const got = [];
			for (const [event, payload, idle] of want) {
				t.emit(event, payload, idle);
				await settle();
				const c = t.calls.at(-1);
				got.push(stateOf(c));
				if (c.cmd !== "/stub/pigeon") return [false, `ran ${c.cmd}`];
				if (c.args.slice(0, 2).join(" ") !== "state pi") return [false, `args ${c.args}`];
				if (!c.args.includes("--pid") || c.args[c.args.indexOf("--pid") + 1] !== String(process.pid)) {
					return [false, `no --pid ${process.pid}: ${c.args}`];
				}
				c.resolve({ code: 0 });
				await settle();
			}
			const expected = want.map((w) => w[3]);
			return [JSON.stringify(got) === JSON.stringify(expected), `got ${JSON.stringify(got)}`];
		},
	},
	{
		name: "a call still running holds the next one back",
		async run() {
			const t = await load();
			t.emit("agent_start");
			t.emit("agent_settled", { aborted: false });
			await settle();
			// Only the first has started: the second waits for it.
			if (t.calls.length !== 1) return [false, `${t.calls.length} calls started at once`];
			t.calls[0].resolve({ code: 0 });
			await settle();
			return [t.calls.length === 2 && stateOf(t.calls[1]) === "done", `then: ${t.calls.map(stateOf)}`];
		},
	},
	{
		name: "a call that fails doesn't stop the ones after it",
		async run() {
			const t = await load();
			t.emit("agent_start");
			t.emit("agent_settled", { aborted: false });
			await settle();
			t.calls[0].reject(new Error("spawn failed"));
			await settle();
			return [t.calls.length === 2 && stateOf(t.calls[1]) === "done", `calls: ${t.calls.map(stateOf)}`];
		},
	},
	{
		name: "ui_prompt_end reads whether Pi is busy when it fires, not when its call runs",
		async run() {
			const t = await load();
			t.emit("ui_prompt_start", { kind: "select" });
			t.emit("ui_prompt_end", { kind: "select" }, true); // idle: a dialog from a command
			await settle();
			t.calls[0].resolve({ code: 0 });
			await settle();
			const got = t.calls.map(stateOf);
			return [JSON.stringify(got) === JSON.stringify(["needs-input --wait select dialog", "off"]), `got ${got}`];
		},
	},
	{
		name: "an aborted run (Esc) clears the pane rather than marking it done",
		async run() {
			const t = await load();
			t.emit("agent_settled", { aborted: true });
			await settle();
			return [stateOf(t.calls[0]) === "off", `got ${stateOf(t.calls[0])}`];
		},
	},
	{
		name: "session_shutdown resolves only once its call, and every call before it, has run",
		async run() {
			const t = await load();
			t.emit("agent_start");
			let done = false;
			Promise.resolve(t.emit("session_shutdown", { reason: "quit" })).then(() => (done = true));
			await settle();
			if (done) return [false, "resolved with calls pending"];
			t.calls[0].resolve({ code: 0 });
			await settle();
			if (done) return [false, "resolved before its own call ran"];
			t.calls[1].resolve({ code: 0 });
			await settle();
			return [done, "never resolved"];
		},
	},
	{
		name: "outside tmux, no handler is registered",
		async run() {
			const t = await load({ TMUX: undefined, TMUX_PANE: undefined, PIGEON_BIN: "/stub/pigeon" });
			const u = await load({ TMUX: "/tmp/x,1,0", TMUX_PANE: undefined, PIGEON_BIN: "/stub/pigeon" });
			return [t.handlers.size === 0 && u.handlers.size === 0, `${t.handlers.size} and ${u.handlers.size} handlers`];
		},
	},
	{
		name: "with no PIGEON_BIN, it runs this checkout's bin/pigeon",
		async run() {
			const t = await load({ TMUX: "/tmp/x,1,0", TMUX_PANE: "%1", PIGEON_BIN: undefined });
			t.emit("agent_start");
			await settle();
			const want = path.join(repo, "bin/pigeon");
			return [t.calls[0]?.cmd === want, `ran ${t.calls[0]?.cmd}, want ${want}`];
		},
	},
];

let failed = 0;
for (const c of cases) {
	let ok;
	let why;
	try {
		[ok, why] = await c.run();
	} catch (err) {
		[ok, why] = [false, String(err?.stack ?? err)];
	}
	console.log(`${ok ? "ok  " : "FAIL"}  ${c.name}`);
	if (!ok) {
		console.log(`      ${why}`);
		failed++;
	}
}
console.log(failed ? `${failed} of ${cases.length} cases failed` : `${cases.length} cases passed`);
process.exit(failed ? 1 : 0);
