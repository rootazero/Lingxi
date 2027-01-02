// Explicit Win32 run only. A fallback to the background keymap must fail this check.
import { test } from "nsh/test";
import { exerciseWorkbenchKeyboard } from "./WorkbenchKeyboard.fixture";

test("foreground Win32 capture reaches both supplements and returns to L1", async () => {
  await exerciseWorkbenchKeyboard("foreground");
});
