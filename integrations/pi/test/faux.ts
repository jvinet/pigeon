/**
 * Test-only Pi extension, after hangman's: a faux model that plays the steps
 * in PIGEON_PI_TEST_STEPS, one per model turn, then says "done". A step is
 * {"tool": NAME, "args": {...}}, a tool call, or {"text": "..."}. No model is
 * called.
 *
 * It also registers an `ask` tool and an `/ask` command, each of which opens a
 * confirm dialog, so a test can drive ui_prompt_start and ui_prompt_end from
 * inside a run and from an idle prompt.
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { fauxAssistantMessage, fauxProvider, fauxToolCall } from "@earendil-works/pi-ai";
import { Type } from "typebox";

interface Step {
	tool?: string;
	args?: Record<string, unknown>;
	text?: string;
}

export default function (pi: ExtensionAPI) {
	const steps = JSON.parse(process.env.PIGEON_PI_TEST_STEPS ?? "[]") as Step[];
	const faux = fauxProvider({ provider: "faux", models: [{ id: "faux-1" }] });
	faux.setResponses([
		...steps.map((s, i) =>
			s.tool
				? fauxAssistantMessage(fauxToolCall(s.tool, s.args ?? {}, { id: `call-${i}` }), { stopReason: "toolUse" })
				: fauxAssistantMessage(s.text ?? ""),
		),
		fauxAssistantMessage("done"),
	]);
	pi.registerProvider(faux.provider);

	pi.registerTool({
		name: "ask",
		label: "Ask",
		description: "Asks the user to confirm",
		parameters: Type.Object({}),
		async execute(_id, _params, _signal, _onUpdate, ctx) {
			const ok = await ctx.ui.confirm("Proceed?", "A test dialog");
			return { content: [{ type: "text", text: String(ok) }], details: {} };
		},
	});
	pi.registerCommand("ask", {
		description: "Opens a test dialog",
		handler: async (_args, ctx) => {
			await ctx.ui.confirm("Proceed?", "A test dialog");
		},
	});
}
