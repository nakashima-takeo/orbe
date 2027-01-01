import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { test } from "node:test";
import { assertConnected, newRegistration, startRelay } from "./relay.js";

const directions = [
  ["device", "mac"],
  ["mac", "device"],
];
// 途中の TCP の送受信バッファーに収まらない量にする。
const flood = Array.from({ length: 400 }, () => randomBytes(65_537));

test("読まない相手へ送り続けると、送っている側だけを 1008 で閉じ、ほかの登録の接続は切れない", async (t) => {
  const relay = await startRelay(t);
  const other = await relay.pair(newRegistration());
  for (const [from, to] of directions) {
    const pair = await relay.pair(newRegistration());
    for (const message of flood) pair[from].send(message);
    await pair[from].assertClosed(1008);
    await assertConnected(other.mac, other.device);

    let received = 0;
    let event = await pair[to].next();
    for (; Buffer.isBuffer(event); event = await pair[to].next()) {
      assert.ok(event.equals(flood[received]));
      received += 1;
    }
    assert.deepEqual(event, { code: 1001, reason: "" });
    assert.ok(received < flood.length);
  }
});

test("64 KiB ずつ受け取られる通信は、合計が 1 MiB を超えても閉じない", async (t) => {
  const relay = await startRelay(t);
  const pair = await relay.pair(newRegistration());
  const messages = Array.from({ length: 64 }, () => randomBytes(1_024));
  for (let round = 0; round < 32; round += 1) {
    for (const [from, to] of directions) {
      for (const message of messages) pair[from].send(message);
      for (const message of messages) assert.deepEqual(await pair[to].next(), message);
    }
  }
});

test("送り終えていない量が分からない環境では、上限が無いときと同じに、すべて渡す", async (t) => {
  const relay = await startRelay(t, { wrapper: "without-buffered-amount.js" });
  const { mac, device } = await relay.pair(newRegistration());
  for (const message of flood) device.send(message);
  for (const message of flood) assert.ok(message.equals(await mac.next()));
  await assertConnected(mac, device);
});
