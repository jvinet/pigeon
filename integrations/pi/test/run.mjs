// End-to-end test of integrations/pi/pigeon.ts in a real Pi, in RPC mode,
// after hangman's. A faux model (faux.ts) plays the steps, and a stub pigeon
// records each call the extension makes, so nothing reaches a model or tmux.
// Each case waits for a state (a Pi event, a recorded call), never for an
// interval.
//
//   node integrations/pi/test/run.mjs     (make test-pi runs it)
//
// PI_BIN names the pi binary (default: pi on PATH).
import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, "../../..");
const extension = path.join(repo, "integrations/pi/pigeon.ts");
const faux = path.join(here, "faux.ts");
const piBin = process.env.PI_BIN || "pi";
const CASE_DEADLINE_MS = 60_000;

/** Resolves once check() returns something truthy; polls a file another process writes. */
function until(check) {
	return new Promise((resolve) => {
		const tick = () => {
			const v = check();
			if (v) resolve(v);
			else setTimeout(tick, 20);
		};
		tick();
	});
}

/** Runs Pi in RPC mode with the pigeon extension, the faux model and a stub pigeon. */
async function runPi({ name, steps = [], prompt = "go", env: extra = {}, during }) {
	const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "pigeon-pi-test-"));
	const callsFile = path.join(tmp, "calls");
	const stub = path.join(tmp, "pigeon");
	fs.writeFileSync(stub, `#!/bin/sh\nprintf '%s\\n' "$*" >>'${callsFile}'\n`, { mode: 0o755 });
	fs.mkdirSync(path.join(tmp, "agent"));
	const env = {
		...process.env,
		PI_CODING_AGENT_DIR: path.join(tmp, "agent"),
		PI_OFFLINE: "1",
		PI_TELEMETRY: "0",
		PI_SKIP_VERSION_CHECK: "1",
		PIGEON_BIN: stub,
		// The extension registers nothing outside tmux; the stub needs no server.
		TMUX: "/nonexistent/pigeon-test,1,0",
		TMUX_PANE: "%9",
		PIGEON_PI_TEST_STEPS: JSON.stringify(steps),
	};
	for (const [k, v] of Object.entries(extra)) {
		if (v === undefined) delete env[k];
		else env[k] = v;
	}
	const args = ["--mode", "rpc", "--no-session", "--provider", "faux", "--model", "faux-1", "-e", extension, "-e", faux];
	const pi = spawn(piBin, args, { cwd: tmp, env, stdio: ["pipe", "pipe", "pipe"] });
	const events = [];
	const watchers = new Set();
	let stderr = "";
	let buf = "";
	pi.stderr.on("data", (d) => (stderr += d));
	pi.stdout.on("data", (d) => {
		buf += d;
		let i;
		while ((i = buf.indexOf("\n")) >= 0) {
			const line = buf.slice(0, i).replace(/\r$/, "");
			buf = buf.slice(i + 1);
			if (!line) continue;
			events.push(JSON.parse(line));
			for (const w of watchers) w();
		}
	});
	const exited = new Promise((r) => pi.on("exit", r));
	const event = (pred) =>
		new Promise((resolve) => {
			const check = () => {
				const e = events.find(pred);
				if (e) {
					watchers.delete(check);
					resolve(e);
				}
			};
			watchers.add(check);
			check();
		});
	const send = (cmd) => pi.stdin.write(`${JSON.stringify(cmd)}\n`);
	// The calls so far, each with `--pid <Pi's pid>` taken out; a call without
	// it, or with another pid, keeps a marker that fails every comparison.
	const calls = () =>
		(fs.existsSync(callsFile) ? fs.readFileSync(callsFile, "utf8") : "")
			.split("\n")
			.filter(Boolean)
			.map((l) => (l.includes(` --pid ${pi.pid}`) ? l.replace(` --pid ${pi.pid}`, "") : `${l} [not --pid ${pi.pid}]`));
	const callsUntil = (pred) => until(() => pred(calls()));
	let timer;
	const deadline = new Promise((_, reject) => {
		timer = setTimeout(() => reject(new Error(`${name}: no result within ${CASE_DEADLINE_MS / 1000}s\n${stderr}`)), CASE_DEADLINE_MS);
	});
	try {
		const work = (async () => {
			send({ id: "p", type: "prompt", message: prompt });
			if (during) await during({ send, event, calls, callsUntil });
			// Quitting fires session_shutdown, whose call the extension awaits.
			pi.stdin.end();
			await exited;
		})();
		await Promise.race([work, deadline]);
		return { calls: calls(), events, stderr };
	} finally {
		clearTimeout(timer);
		if (pi.exitCode === null) pi.kill("SIGKILL");
		fs.rmSync(tmp, { recursive: true, force: true });
	}
}

const has = (calls, s) => calls.includes(`state pi ${s}`);
const at = (s) => `state pi ${s}`;
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

const cases = [
	{
		name: "a run that finishes: off at startup, running, done, and off when Pi quits",
		during: async ({ event, callsUntil }) => {
			await event((e) => e.type === "agent_settled");
			await callsUntil((c) => has(c, "done"));
		},
		check: (r) => [[same(r.calls, [at("off"), at("running"), at("done"), at("off")]), `calls: ${JSON.stringify(r.calls)}`]],
	},
	{
		name: "a dialog in a run: needs-input with its kind, then running again, then done",
		steps: [{ tool: "ask" }],
		during: async ({ event, send, callsUntil }) => {
			const req = await event((e) => e.type === "extension_ui_request" && e.method === "confirm");
			await callsUntil((c) => has(c, "needs-input --wait confirm dialog"));
			send({ type: "extension_ui_response", id: req.id, confirmed: true });
			await event((e) => e.type === "agent_settled");
			await callsUntil((c) => has(c, "done"));
		},
		check: (r) => [
			[
				same(r.calls, [at("off"), at("running"), at("needs-input --wait confirm dialog"), at("running"), at("done"), at("off")]),
				`calls: ${JSON.stringify(r.calls)}`,
			],
		],
	},
	{
		name: "a dialog while Pi is idle (/ask): needs-input, then off",
		prompt: "/ask",
		during: async ({ event, send, callsUntil }) => {
			const req = await event((e) => e.type === "extension_ui_request" && e.method === "confirm");
			await callsUntil((c) => has(c, "needs-input --wait confirm dialog"));
			send({ type: "extension_ui_response", id: req.id, confirmed: false });
			await callsUntil((c) => c.length >= 3);
		},
		check: (r) => [
			[same(r.calls, [at("off"), at("needs-input --wait confirm dialog"), at("off"), at("off")]), `calls: ${JSON.stringify(r.calls)}`],
		],
	},
	{
		name: "Esc during a run: off, not done",
		steps: [{ tool: "bash", args: { command: "sleep 30" } }],
		during: async ({ event, send, callsUntil }) => {
			await event((e) => e.type === "tool_execution_start");
			send({ type: "abort" });
			await event((e) => e.type === "agent_settled");
			await callsUntil((c) => c.length >= 3);
		},
		check: (r) => [
			[same(r.calls, [at("off"), at("running"), at("off"), at("off")]), `calls: ${JSON.stringify(r.calls)}`],
			[!r.calls.some((c) => c.includes(" done ")), "no done"],
		],
	},
	{
		name: "outside tmux, the extension runs nothing",
		env: { TMUX: undefined, TMUX_PANE: undefined },
		during: async ({ event }) => {
			await event((e) => e.type === "agent_settled");
		},
		check: (r) => [[r.calls.length === 0, `calls: ${JSON.stringify(r.calls)}`]],
	},
];

let failed = 0;
for (const c of cases) {
	let checks;
	try {
		const r = await runPi(c);
		checks = c.check(r);
		if (checks.some(([ok]) => !ok)) checks.push([false, `stderr: ${r.stderr.slice(-2000)}`]);
	} catch (err) {
		checks = [[false, String(err?.stack ?? err)]];
	}
	const bad = checks.filter(([ok]) => !ok);
	console.log(`${bad.length ? "FAIL" : "ok  "}  ${c.name}`);
	for (const [, what] of bad) console.log(`      ${what}`);
	if (bad.length) failed++;
}
console.log(failed ? `${failed} of ${cases.length} cases failed` : `${cases.length} cases passed`);
process.exit(failed ? 1 : 0);
