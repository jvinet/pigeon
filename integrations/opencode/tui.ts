// Pigeon's OpenCode plugin entrypoint: a TUI plugin, so it runs in the pane.
// OpenCode provides @opencode/plugin/tui to TUI plugins; pigeon.ts has the
// logic and the measurements behind it. Install: pigeon install opencode.
import { Plugin } from "@opencode/plugin/tui";
import { setup } from "./pigeon.ts";

export default Plugin.define({ id: "pigeon", setup });
