import assert from "node:assert/strict";
import { suite, test } from "node:test";
import { setTimeout } from "node:timers/promises";
import { assertConnected, newRegistration, startRelay } from "./relay.js";

// 部屋は、通信が 10 秒無いと休止する。
async function hibernated(relay, wake) {
  await setTimeout(12_000);
  assert.equal(await relay.roomStarts(), 1);
  await wake();
  assert.equal(await relay.roomStarts(), 2, "部屋が休止していなかった");
}

suite("休止をまたいでも、", { concurrency: true }, () => {
  test("待機中の接続とデバイスが対になり、待機の接続を替えると古い方が閉じる", async (t) => {
    const relay = await startRelay(t, { wrapper: "observer.js" });
    const registration = newRegistration();
    const previous = await relay.mac(registration);
    const device = await relay.device(registration);
    await hibernated(relay, async () => {
      const current = await relay.mac(registration);
      await previous.assertClosed(1001);
      device.send(registration.hello);
      assert.deepEqual(await current.next(), registration.hello);
      await assertConnected(current, device);
    });
  });

  test("一覧と registrationId が残る", async (t) => {
    const relay = await startRelay(t, { wrapper: "observer.js" });
    const [registration, other] = [newRegistration(), newRegistration()];
    const mac = await relay.mac(registration, other);
    const impostor = await relay.device(registration);
    const device = await relay.device(registration);
    await hibernated(relay, async () => {
      impostor.send(other.hello);
      await impostor.assertClosed(1008);
      device.send(registration.hello);
      assert.deepEqual(await mac.next(), registration.hello);
    });
  });

  test("対になった接続の間で渡す", async (t) => {
    const relay = await startRelay(t, { wrapper: "observer.js" });
    const { mac, device } = await relay.pair(newRegistration());
    await hibernated(relay, () => assertConnected(mac, device));
  });

  test("対になった接続の片方を閉じると、もう片方も閉じる", async (t) => {
    const relay = await startRelay(t, { wrapper: "observer.js" });
    const { mac, device } = await relay.pair(newRegistration());
    await hibernated(relay, async () => {
      device.close(1000, "");
      await mac.assertClosed(1001);
    });
  });

  test("本数とつないだ順が残る", async (t) => {
    const relay = await startRelay(t, { wrapper: "observer.js" });
    const registration = newRegistration();
    const oldest = await relay.pair(registration);
    const mac = await relay.mac(registration);
    const second = await relay.device(registration);
    await relay.device(registration);
    await relay.device(registration);
    await hibernated(relay, async () => {
      await relay.device(registration);
      await oldest.device.assertClosed(1008);
      await oldest.mac.assertClosed(1001);
      second.send(registration.hello);
      assert.deepEqual(await mac.next(), registration.hello);
    });
  });
});
