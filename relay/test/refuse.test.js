import assert from "node:assert/strict";
import { test } from "node:test";
import { newRegistration, startRelay, upgrade } from "./relay.js";

function assertRefused({ status, headers, body }, expectedStatus, relayHeader, title) {
  assert.equal(status, expectedStatus, title);
  assert.equal(headers["orbe-relay"], relayHeader, title);
  assert.equal(body, "", title);
}

test("要求の形、Mac の合言葉、一覧の形の順に確かめ、部屋を起動せずに断る", async (t) => {
  const relay = await startRelay(t, { wrapper: "observer.js" });
  const registration = newRegistration();
  const { entry } = registration;
  const mac = { ...upgrade, "Orbe-Token": relay.macToken };
  const wrong = { ...upgrade, "Orbe-Token": registration.token };
  const many = Array.from({ length: 201 }, () => newRegistration().entry).join(",");

  const cases = [
    ["Upgrade が無い", "GET", "/1/mac", { "Orbe-Token": relay.macToken }, 404, undefined],
    ["Upgrade が違う", "GET", "/1/mac", { ...mac, Upgrade: "h2c" }, 404, undefined],
    ["GET でない", "POST", "/1/mac", { "Orbe-Token": relay.macToken }, 404, undefined],
    ["経路が違う", "GET", "/2/mac", mac, 404, undefined],
    ["経路が違い、合言葉も無い", "GET", "/", upgrade, 404, undefined],
    ["Mac の合言葉が無い", "GET", "/1/mac", upgrade, 403, "refused"],
    ["デバイスの合言葉が無い", "GET", "/1/device", upgrade, 403, "refused"],
    ["42 文字", "GET", "/1/mac", { ...mac, "Orbe-Token": relay.macToken.slice(1) }, 403, "refused"],
    ["44 文字", "GET", "/1/mac", { ...mac, "Orbe-Token": `${relay.macToken}A` }, 403, "refused"],
    ["base64url でない文字", "GET", "/1/device", { ...upgrade, "Orbe-Token": "+".repeat(43) }, 403, "refused"],
    ["Mac の合言葉が違う", "GET", "/1/mac", wrong, 403, "refused"],
    ["Mac の合言葉も一覧も違う", "GET", "/1/mac", { ...wrong, "Orbe-Allow": "x" }, 403, "refused"],
    ["一覧が 201 件", "GET", "/1/mac", { ...mac, "Orbe-Allow": many }, 400, undefined],
    ["一覧にハッシュが無い", "GET", "/1/mac", { ...mac, "Orbe-Allow": entry.slice(0, 22) }, 400, undefined],
    ["一覧のハッシュが短い", "GET", "/1/mac", { ...mac, "Orbe-Allow": entry.slice(0, -1) }, 400, undefined],
    ["一覧の末尾に余分な区切り", "GET", "/1/mac", { ...mac, "Orbe-Allow": `${entry},` }, 400, undefined],
    ["一覧に空白", "GET", "/1/mac", { ...mac, "Orbe-Allow": `${entry}, ${entry}` }, 400, undefined],
  ];
  for (const [title, method, path, headers, status, relayHeader] of cases) {
    assertRefused(await relay.request(path, { method, headers }), status, relayHeader, title);
  }
  assert.equal(await relay.roomStarts(), 0);
});

test("デバイスは、待機の接続が無ければ absent、一覧に無ければ refused で断る", async (t) => {
  const relay = await startRelay(t);
  const headers = { ...upgrade, "Orbe-Token": newRegistration().token };
  assertRefused(await relay.request("/1/device", { headers }), 503, "absent");
  await relay.mac(newRegistration());
  assertRefused(await relay.request("/1/device", { headers }), 403, "refused");
});

test("閉じ終えていない接続が 128 本ある relayToken だけを、503 で断る", async (t) => {
  const relay = await startRelay(t);
  const [registration, other] = [newRegistration(), newRegistration()];
  await relay.mac(registration, other);
  // 届いた Close を読まないので、閉じる手順が終わらない。
  for (let count = 0; count < 128; count += 1) await relay.device(registration);
  const headers = { ...upgrade, "Orbe-Token": registration.token };
  assertRefused(await relay.request("/1/device", { headers }), 503, undefined);
  await relay.pair(other);
});

test("閉じ終えた接続と切れた接続は、128 本に数えない", async (t) => {
  const relay = await startRelay(t);
  const registration = newRegistration();
  await relay.mac(registration);
  for (let count = 0; count < 130; count += 1) {
    const device = await relay.device(registration);
    if (count % 2 === 0) {
      device.send(Buffer.alloc(0));
      await device.assertClosed(1008);
    } else {
      device.disconnect();
    }
  }
  await relay.pair(registration);
});

test("一覧は、無くても、空でも、200 件でも受け入れ、新しい待機の接続の一覧だけが効く", async (t) => {
  const relay = await startRelay(t);
  const registrations = Array.from({ length: 200 }, newRegistration);
  const last = { headers: { ...upgrade, "Orbe-Token": registrations.at(-1).token } };

  await relay.open("/1/mac", { "Orbe-Token": relay.macToken });
  assertRefused(await relay.request("/1/device", last), 403, "refused");

  const full = await relay.mac(...registrations);
  const device = await relay.device(registrations.at(-1));
  device.send(registrations.at(-1).hello);
  assert.deepEqual(await full.next(), registrations.at(-1).hello);

  await relay.mac();
  assertRefused(await relay.request("/1/device", last), 403, "refused");

  await relay.mac(registrations[0]);
  await relay.device(registrations[0]);
  assertRefused(await relay.request("/1/device", last), 403, "refused");
});

test("つないだ後に一覧から外れたデバイスは、最初のメッセージで閉じる", async (t) => {
  const relay = await startRelay(t);
  const [removed, kept] = [newRegistration(), newRegistration()];
  await relay.mac(removed, kept);
  const removedDevice = await relay.device(removed);
  const keptDevice = await relay.device(kept);
  const mac = await relay.mac(kept);

  removedDevice.send(removed.hello);
  await removedDevice.assertClosed(1008);
  keptDevice.send(kept.hello);
  assert.deepEqual(await mac.next(), kept.hello);
});
