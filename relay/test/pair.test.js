import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { test } from "node:test";
import { assertConnected, newRegistration, startRelay } from "./relay.js";

test("両方向で、メッセージの順番・区切り・中身を変えずに渡す", async (t) => {
  const relay = await startRelay(t);
  const { mac, device } = await relay.pair(newRegistration());
  const messages = () => [
    ...Array.from({ length: 998 }, (_, index) => randomBytes(1 + (index % 200))),
    Buffer.alloc(0),
    randomBytes(65_537),
  ];
  const [toMac, toDevice] = [messages(), messages()];
  for (const index of toMac.keys()) {
    device.send(toMac[index]);
    mac.send(toDevice[index]);
  }
  for (const index of toMac.keys()) {
    assert.deepEqual(await mac.next(), toMac[index]);
    assert.deepEqual(await device.next(), toDevice[index]);
  }
});

test("黙ったデバイスは待機の接続をふさがず、対になった通信は互いに混ざらない", async (t) => {
  const relay = await startRelay(t);
  const [first, second] = [newRegistration(), newRegistration()];
  const firstMac = await relay.mac(first, second);
  const silent = await relay.device(first);
  const secondDevice = await relay.device(second);
  secondDevice.send(second.hello);
  assert.deepEqual(await firstMac.next(), second.hello);

  const secondMac = await relay.mac(first, second);
  silent.send(first.hello);
  assert.deepEqual(await secondMac.next(), first.hello);

  await assertConnected(firstMac, secondDevice);
  await assertConnected(secondMac, silent);
});

test("片方が閉じると、それまでに送った分が届いてから、もう片方が 1001 で閉じる", async (t) => {
  const relay = await startRelay(t);
  for (const [from, to] of [
    ["device", "mac"],
    ["mac", "device"],
  ]) {
    const pair = await relay.pair(newRegistration());
    const messages = Array.from({ length: 100 }, () => randomBytes(1_000));
    for (const message of messages) pair[from].send(message);
    pair[from].close(4000, "reason");
    for (const message of messages) assert.deepEqual(await pair[to].next(), message);
    await pair[to].assertClosed(1001);
  }
});

test("片方が閉じる手順を踏まずに切れても、もう片方が 1001 で閉じる", async (t) => {
  const relay = await startRelay(t);
  for (const [from, to] of [
    ["device", "mac"],
    ["mac", "device"],
  ]) {
    const pair = await relay.pair(newRegistration());
    pair[from].disconnect();
    await pair[to].assertClosed(1001);
  }
});

test("待機の接続が替わると古い方だけが 1001 で閉じ、対になった接続は切れない", async (t) => {
  const relay = await startRelay(t);
  const registration = newRegistration();
  const pair = await relay.pair(registration);
  const previous = await relay.mac(registration);
  const current = await relay.mac(registration);
  await previous.assertClosed(1001);
  await assertConnected(pair.mac, pair.device);

  const device = await relay.device(registration);
  device.send(registration.hello);
  assert.deepEqual(await current.next(), registration.hello);
});

test("最初のメッセージが届いた時に待機の接続が無ければ、1001 で閉じる", async (t) => {
  const relay = await startRelay(t);
  const registration = newRegistration();
  const mac = await relay.mac(registration);
  const device = await relay.device(registration);
  mac.close(1000, "");
  await mac.next();
  device.send(registration.hello);
  await device.assertClosed(1001);
});

test("最初のメッセージの registrationId が合わなければ 1008 で閉じ、待機の接続は残る", async (t) => {
  const relay = await startRelay(t);
  const [registration, other] = [newRegistration(), newRegistration()];
  const mac = await relay.mac(registration, other);
  for (const message of [Buffer.alloc(0), registration.hello.subarray(0, 15), other.hello]) {
    const device = await relay.device(registration);
    device.send(message);
    await device.assertClosed(1008);
  }
  const device = await relay.device(registration);
  device.send(registration.hello);
  assert.deepEqual(await mac.next(), registration.hello);
});

test("バイナリでないメッセージと、対になる前の Mac のメッセージは、1008 で閉じる", async (t) => {
  const relay = await startRelay(t);
  const registration = newRegistration();

  const waiting = await relay.mac(registration);
  const unpaired = await relay.device(registration);
  unpaired.send(registration.hello.toString("latin1"));
  await unpaired.assertClosed(1008);
  waiting.send(randomBytes(16));
  await waiting.assertClosed(1008);

  for (const [from, to] of [
    ["device", "mac"],
    ["mac", "device"],
  ]) {
    const pair = await relay.pair(registration);
    pair[from].send("text");
    await pair[from].assertClosed(1008);
    await pair[to].assertClosed(1001);
  }
});

test("65,537 バイトを超えるメッセージは、渡さずに 1009 で閉じる", async (t) => {
  const relay = await startRelay(t);
  const registration = newRegistration();
  for (const [from, to] of [
    ["device", "mac"],
    ["mac", "device"],
  ]) {
    const pair = await relay.pair(registration);
    pair[from].send(randomBytes(65_538));
    await pair[from].assertClosed(1009);
    await pair[to].assertClosed(1001);
  }
});

test("1 つの relayToken の 5 本目で、対になったものも含めて最も古い接続だけを 1008 で閉じる", async (t) => {
  const relay = await startRelay(t);
  const [registration, other] = [newRegistration(), newRegistration()];
  const oldest = await relay.pair(registration);
  const otherPair = await relay.pair(other);
  const mac = await relay.mac(registration, other);
  const second = await relay.device(registration);
  const silent = [await relay.device(registration), await relay.device(registration)];
  await assertConnected(oldest.mac, oldest.device);

  const fifth = await relay.device(registration);
  await oldest.device.assertClosed(1008);
  await oldest.mac.assertClosed(1001);

  await assertConnected(otherPair.mac, otherPair.device);
  second.send(registration.hello);
  assert.deepEqual(await mac.next(), registration.hello);
  await assertConnected(mac, second);
  for (const device of [...silent, fifth]) {
    const nextMac = await relay.mac(registration);
    device.send(registration.hello);
    assert.deepEqual(await nextMac.next(), registration.hello);
  }

  await relay.mac(registration);
  await relay.device(registration);
  await second.assertClosed(1008);
  await mac.assertClosed(1001);
});
