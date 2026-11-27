/**
 * Pigeon for OpenCode 2: tells tmux when the agent in this pane changes state.
 * tui.ts is the entrypoint OpenCode loads; this file holds the logic, and
 * imports nothing from OpenCode, so it can be tested on its own.
 *
 *   OpenCode event                     Pigeon state
 *   (the TUI starts, and quits)        off
 *   session.execution.started          running
 *   permission.asked                   needs-input, waiting on "<action> permission"
 *   permission.replied                 running (a rejection is then interrupted)
 *   form.created                       needs-input, waiting on "question: <title>"
 *   form.replied, form.cancelled       running
 *   session.execution.succeeded        done
 *   session.execution.failed           done, with the error's type
 *   session.execution.interrupted      off (Esc, or a rejected permission)
 *
 * Measured on OpenCode 2.0.18 (docs/design/pigeon.md, V3):
 *
 * - Plugins run in a background service that every TUI on the machine
 *   shares, and that service keeps the TMUX_PANE of whichever pane started
 *   it. Only a plugin's TUI part runs in the pane, so Pigeon is a TUI plugin.
 * - Every TUI gets every session's events, so each acts only on the session it
 *   shows (ui.router.current()), or on one whose run started while it
 *   showed it. A subagent's session counts as its root's: its permission
 *   prompts wait on the same pane, and its own runs end nothing.
 *
 * Each event runs this checkout's bin/pigeon with no shell, one call at a time
 * through a promise chain, so the calls keep their order. --pid is the TUI's
 * own pid: it owns the pane's terminal. PIGEON_BIN names another pigeon, for
 * tests.
 */
import { spawn, spawnSync } from "node:child_process";
import { realpathSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

/** The parts of OpenCode's TUI plugin context that Pigeon uses. */
export interface Context {
	ui: { router: { current(): { type: string; sessionID?: string } | undefined } };
	data: {
		on(event: string, handler: (event: { data: any }) => void): () => void;
		session: { root(sessionID: string): string | undefined };
	};
}

export interface Deps {
	env: Record<string, string | undefined>;
	pid: number;
	/** Runs pigeon with args and resolves when it exits; never rejects. */
	run(args: string[]): Promise<void>;
	/** Runs pigeon with args and returns when it exits, for the last call. */
	runSync(args: string[]): void;
}

/** This checkout's bin/pigeon. The plugin directory is a symlink into the checkout, so it is resolved first. */
export function defaultPigeon(): string {
	let dir = dirname(fileURLToPath(import.meta.url));
	try {
		dir = realpathSync(dir);
	} catch {
		// Keep the unresolved directory.
	}
	return join(dir, "..", "..", "bin", "pigeon");
}

function processDeps(): Deps {
	const bin = process.env.PIGEON_BIN || defaultPigeon();
	return {
		env: process.env,
		pid: process.pid,
		run: (args) =>
			new Promise((resolve) => {
				const child = spawn(bin, args, { stdio: "ignore" });
				child.on("error", () => resolve());
				child.on("exit", () => resolve());
			}),
		runSync: (args) => {
			spawnSync(bin, args, { stdio: "ignore", timeout: 5000 });
		},
	};
}

/** The plugin's setup: subscribes to the events above; returns the cleanup OpenCode runs on unload. */
export function setup(context: Context, deps: Deps = processDeps()): (() => void) | undefined {
	// Outside tmux there is no pane to mark.
	if (!deps.env.TMUX || !deps.env.TMUX_PANE) return undefined;

	const pid = String(deps.pid);
	let queue: Promise<void> = Promise.resolve();
	const state = (s: string, ...extra: string[]) => {
		queue = queue.then(() => deps.run(["state", "opencode", s, "--pid", pid, ...extra]));
	};

	// Root sessions whose run started while this TUI showed them.
	const mine = new Set<string>();
	const shown = (): string | undefined => {
		const c = context.ui.router.current();
		return c?.type === "session" ? c.sessionID : undefined;
	};
	const rootOf = (id: string): string => {
		try {
			return context.data.session.root(id) ?? id;
		} catch {
			return id;
		}
	};
	// Whether an event for session id belongs to this TUI.
	const ours = (id: string | undefined): boolean => {
		if (!id) return false;
		const root = rootOf(id);
		return mine.has(root) || root === shown();
	};
	// A run's own start and end count only for a root session.
	const isRoot = (id: string | undefined): id is string => Boolean(id) && rootOf(id as string) === id;

	state("off");
	const stops = [
		context.data.on("session.execution.started", (e) => {
			const id = e.data?.sessionID;
			if (!isRoot(id) || !(mine.has(id) || id === shown())) return;
			mine.add(id);
			state("running");
		}),
		context.data.on("permission.asked", (e) => {
			if (!ours(e.data?.sessionID)) return;
			state("needs-input", "--wait", `${e.data.action ?? "tool"} permission`);
		}),
		context.data.on("permission.replied", (e) => {
			if (ours(e.data?.sessionID)) state("running");
		}),
		context.data.on("form.created", (e) => {
			const form = e.data?.form;
			if (!ours(form?.sessionID)) return;
			const title = form.fields?.[0]?.title;
			const kind = form.metadata?.kind;
			state("needs-input", "--wait", kind === "question" ? `question${title ? `: ${title}` : ""}` : `${kind ?? "form"} input`);
		}),
		context.data.on("form.replied", (e) => {
			if (ours(e.data?.sessionID)) state("running");
		}),
		context.data.on("form.cancelled", (e) => {
			if (ours(e.data?.sessionID)) state("running");
		}),
		context.data.on("session.execution.succeeded", (e) => {
			const id = e.data?.sessionID;
			if (!isRoot(id) || !ours(id)) return;
			mine.delete(id);
			state("done");
		}),
		context.data.on("session.execution.failed", (e) => {
			const id = e.data?.sessionID;
			if (!isRoot(id) || !ours(id)) return;
			mine.delete(id);
			state("done", "--error", String(e.data?.error?.type ?? "error"));
		}),
		context.data.on("session.execution.interrupted", (e) => {
			const id = e.data?.sessionID;
			if (!isRoot(id) || !ours(id)) return;
			mine.delete(id);
			state("off");
		}),
	];

	return () => {
		for (const stop of stops) stop();
		// OpenCode is quitting: clear the pane now, before the process goes.
		deps.runSync(["state", "opencode", "off", "--pid", pid]);
	};
}
