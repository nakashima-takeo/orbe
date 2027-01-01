import { DurableObject } from "cloudflare:workers";

const maxMessageBytes = 65_537;
const maxUnsentBytes = 1_048_576;
const maxConnectionsPerToken = 4;
const maxSocketsPerToken = 128;
const tokenForm = /^[\w-]{43}$/;
const allowForm = /^([\w-]{22}:[\w-]{43}(,[\w-]{22}:[\w-]{43}){0,199})?$/;

export default {
  async fetch(request, env) {
    const { pathname } = new URL(request.url);
    const isMac = pathname === "/1/mac";
    const isWebSocket = request.method === "GET" && request.headers.get("Upgrade") === "websocket";
    if (!isWebSocket || !(isMac || pathname === "/1/device")) return reject(404);

    const token = request.headers.get("Orbe-Token") ?? "";
    if (!tokenForm.test(token)) return reject(403, "refused");
    const tokenHash = await hash(token);
    if (!isMac) return enterRoom(env, "device", { "Orbe-Token-Hash": tokenHash });

    if (!isEqual(tokenHash, env.MAC_TOKEN_HASH)) return reject(403, "refused");
    const allow = request.headers.get("Orbe-Allow") ?? "";
    if (!allowForm.test(allow)) return reject(400);
    return enterRoom(env, "mac", { "Orbe-Allow": allow });
  },
};

// 休止すると変数は消える。接続ごとの状態は、WebSocket に添えた値とタグだけに置く。
export class Room extends DurableObject {
  fetch(request) {
    return new URL(request.url).pathname === "/mac"
      ? this.acceptMac(request.headers.get("Orbe-Allow") ?? "")
      : this.acceptDevice(request.headers.get("Orbe-Token-Hash"));
  }

  acceptMac(allow) {
    const previous = this.waitingMac();
    if (previous) this.close(previous, 1001);
    return this.accept("mac", { allow });
  }

  acceptDevice(tokenHash) {
    const mac = this.waitingMac();
    if (!mac) return reject(503, "absent");
    const registration = stateOf(mac)
      .allow.split(",")
      .find((entry) => isEqual(entry.slice(23), tokenHash));
    if (!registration) return reject(403, "refused");
    // 閉じる手順が終わらない接続は部屋に残る。部屋の上限（32,768 本）に達すると、ほかの登録もつなげなくなる。
    if (this.ctx.getWebSockets(tokenHash).length >= maxSocketsPerToken) return reject(503);

    const connections = this.openSockets(tokenHash);
    connections.sort((a, b) => stateOf(a).order - stateOf(b).order);
    const order = connections.length > 0 ? stateOf(connections.at(-1)).order + 1 : 0;
    if (connections.length >= maxConnectionsPerToken) this.close(connections[0], 1008);
    return this.accept(tokenHash, { registration, order });
  }

  accept(group, state) {
    const { 0: client, 1: server } = new WebSocketPair();
    const id = crypto.randomUUID();
    this.ctx.acceptWebSocket(server, [group, id]);
    server.serializeAttachment({ ...state, id });
    return new Response(null, { status: 101, webSocket: client });
  }

  // await を挟むと、次のメッセージが先に進み、順番が入れ替わりうる。
  webSocketMessage(socket, message) {
    // 閉じた後も、相手が閉じ終えるまでは届く。
    if (socket.readyState !== WebSocket.OPEN) return;
    if (typeof message === "string") return this.close(socket, 1008);
    if (message.byteLength > maxMessageBytes) return this.close(socket, 1009);

    const { peer } = stateOf(socket);
    if (!peer) return this.pair(socket, message);
    const [receiver] = this.openSockets(peer);
    if (!receiver) return this.close(socket, 1001);
    // 相手が読まない分は部屋のメモリーに溜まり、尽きるとほかの登録の接続も切れる。
    if (receiver.bufferedAmount > maxUnsentBytes) return this.close(socket, 1008);
    receiver.send(message);
  }

  pair(device, message) {
    const state = stateOf(device);
    const registrationId = base64url(message.slice(0, 16));
    if (!state.registration?.startsWith(`${registrationId}:`)) return this.close(device, 1008);
    const mac = this.waitingMac();
    if (!mac) return this.close(device, 1001);
    const { id, allow } = stateOf(mac);
    if (!allow.split(",").includes(state.registration)) return this.close(device, 1008);

    device.serializeAttachment({ ...state, peer: id });
    mac.serializeAttachment({ id, peer: state.id });
    mac.send(message);
  }

  // 相手が閉じたときも、こちらから閉じ返さないと、閉じる手順が終わらない。
  webSocketClose(socket) {
    this.close(socket, 1001);
  }

  webSocketError(socket) {
    this.close(socket, 1001);
  }

  close(socket, code) {
    socket.close(code);
    const { peer } = stateOf(socket);
    if (peer) for (const other of this.openSockets(peer)) other.close(1001);
  }

  waitingMac() {
    return this.openSockets("mac").find((mac) => !stateOf(mac).peer);
  }

  openSockets(tag) {
    return this.ctx
      .getWebSockets(tag)
      .filter((socket) => socket.readyState === WebSocket.OPEN);
  }
}

function enterRoom(env, role, headers) {
  return env.ROOM.getByName("room").fetch(`https://room/${role}`, {
    headers: { Upgrade: "websocket", ...headers },
  });
}

function reject(status, relay) {
  return new Response(null, { status, headers: relay ? { "Orbe-Relay": relay } : {} });
}

function stateOf(socket) {
  return socket.deserializeAttachment();
}

async function hash(token) {
  const bytes = Uint8Array.fromBase64(token, { alphabet: "base64url" });
  return base64url(await crypto.subtle.digest("SHA-256", bytes));
}

function base64url(buffer) {
  return new Uint8Array(buffer).toBase64({ alphabet: "base64url", omitPadding: true });
}

function isEqual(a, b) {
  const encoder = new TextEncoder();
  return (
    a.length === b.length && crypto.subtle.timingSafeEqual(encoder.encode(a), encoder.encode(b))
  );
}
