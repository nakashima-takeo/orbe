import assert from "node:assert/strict";
import { createHash, randomBytes } from "node:crypto";
import { once } from "node:events";
import { readFile } from "node:fs/promises";
import { request } from "node:http";
import { text } from "node:stream/consumers";
import { Miniflare } from "miniflare";

const read = (path) => readFile(new URL(path, import.meta.url), "utf8");
export const program = await read("../worker.js");
const metadata = JSON.parse(await read("../metadata.json"));
const [room] = metadata.bindings;

const secrets = new Set();

function secret(bytes) {
  for (const encoding of ["base64url", "base64", "hex"]) secrets.add(bytes.toString(encoding));
  return bytes;
}

function hash(token) {
  return secret(createHash("sha256").update(token).digest()).toString("base64url");
}

export function newRegistration() {
  const id = secret(randomBytes(16));
  const token = secret(randomBytes(32));
  return {
    token: token.toString("base64url"),
    entry: `${id.toString("base64url")}:${hash(token)}`,
    hello: Buffer.concat([id, secret(randomBytes(81))]),
  };
}

export async function launch({ macToken, port = 0, wrapper, output = [] }) {
  return new Miniflare({
    cf: false,
    enableDevRegistry: false,
    host: "127.0.0.1",
    port,
    verbose: true,
    handleStructuredLogs: ({ message }) => output.push(message),
    workers: [
      {
        config: {
          name: "relay",
          compatibilityDate: metadata.compatibility_date,
          manifest: {
            mainModule: wrapper ?? metadata.main_module,
            modules: {
              [metadata.main_module]: { type: "esm", contents: program },
              ...(wrapper && { [wrapper]: { type: "esm", contents: await read(wrapper) } }),
            },
          },
          env: {
            [room.name]: { type: "durable-object", worker: "relay", exportName: room.class_name },
            MAC_TOKEN_HASH: { type: "text", value: hash(macToken) },
          },
          exports: { [room.class_name]: { type: "durable-object", storage: "sqlite" } },
        },
      },
    ],
  });
}

export async function startRelay(t, { wrapper } = {}) {
  const macTokenBytes = secret(randomBytes(32));
  const macToken = macTokenBytes.toString("base64url");
  const output = [];
  const miniflare = await launch({ macToken: macTokenBytes, wrapper, output });
  const connections = [];
  t.after(async () => {
    for (const connection of connections) connection.disconnect();
    await miniflare.dispose();
    const log = output.join("\n");
    for (const value of secrets) assert.ok(!log.includes(value), "秘密の値が出力に現れた");
  });
  const origin = await miniflare.ready;

  const relay = {
    macToken,
    output,
    request: (path, options) => send(new URL(path, origin), options),
    roomStarts: async () => Number((await relay.request("/starts")).body),
    async open(path, headers) {
      const connection = await Connection.open(new URL(path, origin), headers);
      connections.push(connection);
      return connection;
    },
    mac: (...registrations) =>
      relay.open("/1/mac", {
        "Orbe-Token": macToken,
        "Orbe-Allow": registrations.map(({ entry }) => entry).join(","),
      }),
    device: ({ token }) => relay.open("/1/device", { "Orbe-Token": token }),
    async pair(registration) {
      const mac = await relay.mac(registration);
      const device = await relay.device(registration);
      device.send(registration.hello);
      assert.deepEqual(await mac.next(), registration.hello);
      return { mac, device };
    },
  };
  return relay;
}

export const upgrade = {
  Connection: "Upgrade",
  Upgrade: "websocket",
  "Sec-WebSocket-Version": "13",
  "Sec-WebSocket-Key": randomBytes(16).toString("base64"),
};

async function send(url, { method = "GET", headers = {} } = {}) {
  const [response] = await once(request(url, { method, headers }).end(), "response");
  return { status: response.statusCode, headers: response.headers, body: await text(response) };
}

// Node の WebSocket は、TCP の接続が終わるまで、閉じたことを知らせない。Close の到着を見るため、フレームを直接読む。
class Connection {
  #socket;
  #chunks;
  #received = Buffer.alloc(0);
  #closeSent = false;

  static async open(url, headers) {
    const opening = request(url, { headers: { ...upgrade, ...headers } }).end();
    const [, socket, head] = await once(opening, "upgrade");
    socket.unshift(head);
    return new Connection(socket);
  }

  constructor(socket) {
    this.#socket = socket;
    this.#chunks = socket[Symbol.asyncIterator]();
    socket.on("error", () => {});
  }

  async next() {
    const [type, shortSize] = await this.#read(2);
    let size = shortSize;
    if (shortSize === 126) size = (await this.#read(2)).readUInt16BE();
    if (shortSize === 127) size = Number((await this.#read(8)).readBigUInt64BE());
    const payload = await this.#read(size);
    if (type === 0x82) return payload;
    assert.equal(type, 0x88);
    if (!this.#closeSent) this.#write(0x88, payload);
    return { code: payload.readUInt16BE(), reason: payload.toString("utf8", 2) };
  }

  async assertClosed(code) {
    assert.deepEqual(await this.next(), { code, reason: "" });
  }

  send(data) {
    this.#write(typeof data === "string" ? 0x81 : 0x82, Buffer.from(data));
  }

  close(code, reason) {
    const payload = Buffer.from(`\0\0${reason}`);
    payload.writeUInt16BE(code);
    this.#write(0x88, payload);
    this.#closeSent = true;
  }

  disconnect() {
    this.#socket.destroy();
  }

  async #read(size) {
    while (this.#received.length < size) {
      const { value, done } = await this.#chunks.next();
      assert.ok(!done, "Close が届かないまま、接続が終わった");
      this.#received = Buffer.concat([this.#received, value]);
    }
    const bytes = this.#received.subarray(0, size);
    this.#received = this.#received.subarray(size);
    return bytes;
  }

  #write(type, payload) {
    const size = payload.length;
    const header = Buffer.alloc(size < 126 ? 6 : size < 65_536 ? 8 : 14);
    header[0] = type;
    header[1] = 0x80 | (size < 126 ? size : size < 65_536 ? 126 : 127);
    if (size >= 65_536) header.writeBigUInt64BE(BigInt(size), 2);
    else if (size >= 126) header.writeUInt16BE(size, 2);
    this.#socket.write(Buffer.concat([header, payload]));
  }
}

export async function assertConnected(a, b) {
  for (const [from, to] of [
    [a, b],
    [b, a],
  ]) {
    const message = randomBytes(32);
    from.send(message);
    assert.deepEqual(await to.next(), message);
  }
}
