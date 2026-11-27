/**
 * Pigeon for Pi: tells tmux when the agent in this pane changes state.
 *
 *   Pi event           Pigeon state
 *   session_start      off
 *   agent_start        running
 *   ui_prompt_start    needs-input, waiting on "<kind> dialog"
 *   ui_prompt_end      running if Pi is busy, otherwise off
 *   agent_settled      done, or off when the run was aborted (Esc)
 *   session_shutdown   off
 *
 * agent_settled, not agent_end: after agent_end Pi can still retry, compact
 * or run queued messages. Pi has no permission prompts of its own, so it
 * reaches needs-input only through an extension's dialog.
 *
 * Each event runs this checkout's bin/pigeon with pi.exec, which uses no
 * shell, one call at a time through a promise chain, so the calls keep their
 * order: Pi awaits no ui_prompt handler. --pid is Pi's own pid. A `pi -p`
 * that Pi's bash tool starts loads this extension too and inherits TMUX_PANE,
 * but it runs in a new session with no terminal, so Pigeon drops its events.
 *
 * Install: `pigeon install pi` adds this file's path to "extensions" in
 * ~/.pi/agent/settings.json. PIGEON_BIN names another pigeon, for tests.
 */
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const PIGEON = process.env.PIGEON_BIN || join(dirname(fileURLToPath(import.meta.url)), "..", "..", "bin", "pigeon");

export default function (pi: ExtensionAPI) {
	// Outside tmux there is no pane to mark, so no process is started at all.
	if (!process.env.TMUX || !process.env.TMUX_PANE) return;

	let queue: Promise<unknown> = Promise.resolve();
	// state queues one `pigeon state pi STATE` behind the calls before it. A
	// failure is Pigeon's to log; it never reaches Pi.
	const state = (s: string, ...extra: string[]): Promise<unknown> => {
		queue = queue.then(() =>
			pi.exec(PIGEON, ["state", "pi", s, "--pid", String(process.pid), ...extra]).catch(() => undefined),
		);
		return queue;
	};

	pi.on("session_start", () => {
		void state("off");
	});
	pi.on("agent_start", () => {
		void state("running");
	});
	pi.on("ui_prompt_start", (event) => {
		void state("needs-input", "--wait", `${event.kind} dialog`);
	});
	pi.on("ui_prompt_end", (_event, ctx) => {
		// Read now, not when the queued call runs.
		void state(ctx.isIdle() ? "off" : "running");
	});
	pi.on("agent_settled", (event) => {
		void state(event.aborted ? "off" : "done");
	});
	// Awaited, so Pi doesn't exit before the pane is cleared.
	pi.on("session_shutdown", async () => {
		await state("off");
	});
}
