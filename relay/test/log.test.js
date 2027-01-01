import assert from "node:assert/strict";
import { test } from "node:test";
import { program, startRelay } from "./relay.js";

test("プログラムは、ログにもストレージにも書かない", () => {
  assert.doesNotMatch(program, /console|storage/);
});

test("秘密の値を探す対象に、workerd の出力が入っている", async (t) => {
  const relay = await startRelay(t, { wrapper: "observer.js" });
  await relay.request("/log", { headers: { Text: "written-by-the-program" } });
  while (!relay.output.some((message) => message.includes("written-by-the-program"))) {
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
});
