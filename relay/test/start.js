import { launch } from "./relay.js";

// Swift のテスト（RelayRouteTests+Program）も同じ値を使う。この Mac の中からしかつなげないので、固定値でよい。
const macToken = Buffer.alloc(32, 7);

const miniflare = await launch({ macToken, port: Number(process.env.PORT ?? 8787) });
for (const signal of ["SIGINT", "SIGTERM"]) process.once(signal, () => miniflare.dispose());
console.log(`ORBE_RELAY_URL=${(await miniflare.ready).origin}`);
