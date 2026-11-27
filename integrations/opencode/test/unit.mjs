// Unit tests of integrations/opencode/pigeon.ts against a fake OpenCode TUI
// plugin context, with the event payloads measured on OpenCode 2.0.18. No
// OpenCode, no tmux: deps.run records each call and returns a promise the
// test settles. Node runs the .ts directly (type stripping).
//
//   node --preserve-symlinks integrations/opencode/test/unit.mjs   (make test-opencode)
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, "../../..");
const { setup, defaultPigeon } = await import(pathToFileURL(path.join(repo, "integrations/opencode/pigeon.ts")).href);

const PID = 4242;
const S1 = "ses_shown";
const S2 = "ses_other_tui";
const CHILD = "ses_subagent";

/** A fake context and deps; current is what this TUI shows. */
function harness({ env = { TMUX: "/tmp/x,1,0", TMUX_PANE: "%3" } } = {}) {
	const handlers = new Map();
	const calls = [];
	const sync = [];
	const roots = { [CHILD]: S1 };
	const t = {
		current: { type: "session", sessionID: S1 },
		calls,
		sync,
		handlers,
	};
	const context = {
		ui: { router: { current: () => t.current } },
		data: {
			on(event, fn) {
				handlers.set(event, fn);
				return () => handlers.delete(event);
			},
			session: { root: (id) => roots[id] ?? id },
		},
	};
	const deps = {
		env,
		pid: PID,
		run: (args) => new Promise((resolve) => calls.push({ args, resolve })),
		runSync: (args) => sync.push(args),
	};
	t.cleanup = setup(context, deps);
	t.emit = (event, data) => handlers.get(event)?.({ data });
	return t;
}

const settle = () => new Promise((r) => setImmediate(r));

/** Settles every call so far, in order, and returns their states. */
async function drain(t) {
	for (let i = 0; i < 50; i++) {
		await settle();
		const next = t.calls.find((c) => !c.done);
		if (!next) break;
		next.done = true;
		next.resolve();
	}
	return t.calls.map((c) => c.args.slice(2).join(" ").replace(` --pid ${PID}`, ""));
}

const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

const cases = [
	{
		name: "a run in the session this TUI shows: off at start, running, then done; each call is `state opencode ... --pid <TUI pid>`",
		async run() {
			const t = harness();
			t.emit("session.execution.started", { sessionID: S1 });
			t.emit("session.execution.succeeded", { sessionID: S1 });
			const got = await drain(t);
			const pidOk = t.calls.every((c) => c.args[0] === "state" && c.args[1] === "opencode" && c.args.join(" ").includes(`--pid ${PID}`));
			return [same(got, ["off", "running", "done"]) && pidOk, `got ${JSON.stringify(got)}`];
		},
	},
	{
		name: "another TUI's session, which every TUI hears, changes nothing here",
		async run() {
			const t = harness();
			t.current = { type: "home" };
			for (const ev of ["session.execution.started", "session.execution.succeeded"]) t.emit(ev, { sessionID: S2 });
			t.emit("permission.asked", { sessionID: S2, action: "edit" });
			t.emit("form.created", { form: { sessionID: S2, metadata: { kind: "question" }, fields: [{ title: "Color" }] } });
			const got = await drain(t);
			return [same(got, ["off"]), `got ${JSON.stringify(got)}`];
		},
	},
	{
		name: "a run keeps its pane after you look at something else",
		async run() {
			const t = harness();
			t.emit("session.execution.started", { sessionID: S1 });
			t.current = { type: "home" };
			t.emit("permission.asked", { sessionID: S1, action: "bash" });
			t.emit("session.execution.succeeded", { sessionID: S1 });
			const got = await drain(t);
			return [same(got, ["off", "running", "needs-input --wait bash permission", "done"]), `got ${JSON.stringify(got)}`];
		},
	},
	{
		name: "a permission: needs-input with its action, then running once answered",
		async run() {
			const t = harness();
			t.emit("session.execution.started", { sessionID: S1 });
			t.emit("permission.asked", { id: "per_1", sessionID: S1, action: "edit", resources: ["hello.txt"], metadata: { files: [{ patch: "+secret" }] } });
			t.emit("permission.replied", { sessionID: S1, requestID: "per_1", reply: "once" });
			const got = await drain(t);
			const leaked = t.calls.some((c) => c.args.join(" ").includes("secret") || c.args.join(" ").includes("hello.txt"));
			return [same(got, ["off", "running", "needs-input --wait edit permission", "running"]) && !leaked, `got ${JSON.stringify(got)}`];
		},
	},
	{
		name: "a question: needs-input on its title; a reply or a cancel is running again",
		async run() {
			const t = harness();
			t.emit("session.execution.started", { sessionID: S1 });
			const form = { id: "frm_1", sessionID: S1, title: "Questions", metadata: { kind: "question" }, fields: [{ key: "q0", title: "Color" }] };
			t.emit("form.created", { form });
			t.emit("form.replied", { id: "frm_1", sessionID: S1, answer: { q0: "Red" } });
			t.emit("form.created", { form });
			t.emit("form.cancelled", { id: "frm_1", sessionID: S1 });
			const got = await drain(t);
			const want = ["off", "running", "needs-input --wait question: Color", "running", "needs-input --wait question: Color", "running"];
			return [same(got, want), `got ${JSON.stringify(got)}`];
		},
	},
	{
		name: "a subagent's prompt waits on its root's pane, and its own run ends nothing",
		async run() {
			const t = harness();
			t.emit("session.execution.started", { sessionID: S1 });
			t.emit("session.execution.started", { sessionID: CHILD });
			t.emit("permission.asked", { sessionID: CHILD, action: "bash" });
			t.emit("permission.replied", { sessionID: CHILD, reply: "once" });
			t.emit("session.execution.succeeded", { sessionID: CHILD });
			t.emit("session.execution.succeeded", { sessionID: S1 });
			const got = await drain(t);
			return [same(got, ["off", "running", "needs-input --wait bash permission", "running", "done"]), `got ${JSON.stringify(got)}`];
		},
	},
	{
		name: "a failed run is done, carrying the error's type and never its message",
		async run() {
			const t = harness();
			t.emit("session.execution.started", { sessionID: S1 });
			t.emit("session.execution.failed", { sessionID: S1, error: { type: "rate_limit", message: "the provider said no", status: 429 } });
			const got = await drain(t);
			const leaked = t.calls.some((c) => c.args.join(" ").includes("provider said"));
			return [same(got, ["off", "running", "done --error rate_limit"]) && !leaked, `got ${JSON.stringify(got)}`];
		},
	},
	{
		name: "Esc, or a rejected permission, interrupts the run: off",
		async run() {
			const t = harness();
			t.emit("session.execution.started", { sessionID: S1 });
			t.emit("session.execution.interrupted", { sessionID: S1, reason: "user" });
			const got = await drain(t);
			return [same(got, ["off", "running", "off"]), `got ${JSON.stringify(got)}`];
		},
	},
	{
		name: "a call still running holds the next one back",
		async run() {
			const t = harness();
			t.emit("session.execution.started", { sessionID: S1 });
			t.emit("session.execution.succeeded", { sessionID: S1 });
			await settle();
			// Only the first, the startup off, has started.
			if (t.calls.length !== 1) return [false, `${t.calls.length} calls started at once`];
			const got = await drain(t);
			return [same(got, ["off", "running", "done"]), `then: ${JSON.stringify(got)}`];
		},
	},
	{
		name: "quitting unsubscribes and clears the pane before returning",
		async run() {
			const t = harness();
			t.cleanup();
			const synced = same(t.sync, [["state", "opencode", "off", "--pid", String(PID)]]);
			return [synced && t.handlers.size === 0, `sync ${JSON.stringify(t.sync)}, ${t.handlers.size} handlers left`];
		},
	},
	{
		name: "outside tmux, nothing is subscribed and nothing runs",
		async run() {
			const t = harness({ env: { TMUX: "/tmp/x,1,0" } });
			const u = harness({ env: {} });
			return [t.cleanup === undefined && u.handlers.size === 0 && t.calls.length + u.calls.length === 0, "something ran"];
		},
	},
	{
		name: "it runs this checkout's bin/pigeon, also through a symlinked plugin directory",
		async run() {
			const want = path.join(repo, "bin/pigeon");
			const direct = defaultPigeon();
			// The installed plugin is a symlink in ~/.config/opencode/plugins/.
			// This file runs with --preserve-symlinks, so import.meta.url keeps
			// the link's path, as a runtime that doesn't resolve it would.
			const dir = fs.mkdtempSync(path.join(os.tmpdir(), "pigeon-oc-"));
			fs.symlinkSync(path.join(repo, "integrations/opencode"), path.join(dir, "pigeon"));
			const linked = await import(pathToFileURL(path.join(dir, "pigeon/pigeon.ts")).href);
			const viaLink = linked.defaultPigeon();
			fs.rmSync(dir, { recursive: true, force: true });
			return [direct === want && viaLink === want, `direct ${direct}, via the link ${viaLink}, want ${want}`];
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
