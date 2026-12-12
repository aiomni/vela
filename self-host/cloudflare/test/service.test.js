import { after, test } from "node:test";
import assert from "node:assert/strict";
import { createHash, createHmac, randomBytes, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { Miniflare, convertV4MiniflareOptions } from "miniflare";

const master = randomBytes(32).toString("hex");
const hex = text => createHash("sha256").update(text).digest("hex");
const id = randomUUID();
const config = readFileSync(new URL("../cloudflare.config.ts", import.meta.url), "utf8");
const [, compatibilityDate] = config.match(/compatibilityDate:\s*"(\d{4}-\d{2}-\d{2})"/);
const runtime = new Miniflare(convertV4MiniflareOptions({
  modules: true, compatibilityDate,
  script: readFileSync(new URL("../.cloudflare/output/v1/workers/default/bundle/index.js", import.meta.url), "utf8"),
  durableObjects: { HOSTS: { className: "HostRoom", useSQLite: true } },
  bindings: { ENROLLMENT_SECRET: master, TURN_KEY_ID: "fixture", TURN_KEY_TOKEN: "test-token" },
  outboundService: async request => {
    assert.equal(request.url, "https://rtc.live.cloudflare.com/v1/turn/keys/fixture/credentials/generate-ice-servers");
    assert.equal(request.headers.get("Authorization"), "Bearer test-token");
    assert.deepEqual(await request.json(), { ttl: 86400 });
    return Response.json({ iceServers: [{ urls: ["turns:turn.cloudflare.com:443?transport=tcp"], username: "fixture", credential: "fixture" }] });
  }
}));
after(() => runtime.dispose());
const request = (path, token, options = {}) => runtime.dispatchFetch("https://test.invalid/v1/hosts/" + id + "/" + path, {
  ...options, headers: { Authorization: "Bearer " + token, ...options.headers }
});
function waitFor(socket, event) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error("Missing WebSocket " + event)), 3000);
    socket.addEventListener(event, value => { clearTimeout(timer); resolve(value); }, { once: true });
  });
}
test("enrollment, role separation, hibernating socket and correlated RPC", async () => {
  const host = randomBytes(32).toString("hex");
  const viewer = hex("viewer:" + host);
  const registration = createHmac("sha256", master).update(id).digest("hex");
  const enroll = { method: "POST", body: JSON.stringify({ host: hex(host), viewer: hex(viewer) }) };
  assert.equal((await request("register", viewer, enroll)).status, 401);
  assert.equal((await request("register", registration, enroll)).status, 200);
  assert.equal((await request("register", registration, enroll)).status, 200);
  assert.equal((await request("register", registration, { ...enroll, body: JSON.stringify({ host: hex(viewer), viewer: hex(host) }) })).status, 409);
  assert.equal((await request("status", viewer)).status, 503);
  assert.equal((await request("ice", viewer, { method: "POST" })).status, 401);
  const epoch = randomUUID();
  const headers = { Upgrade: "websocket", "X-Vela-Epoch": epoch, "X-Vela-Viewer": hex(viewer) };
  assert.equal((await request("socket", viewer, { headers })).status, 401);
  const ws = (await request("socket", host, { headers })).webSocket;
  assert.ok(ws);
  ws.accept();
  ws.addEventListener("message", ({ data }) => ws.send(data), { once: true });
  assert.deepEqual(await (await request("status", viewer)).json(), { epoch });
  const ice = await request("ice", host, { method: "POST" });
  assert.equal(ice.status, 200);
  assert.equal((await ice.json()).iceServers.length, 1);
  const frame = { id: randomUUID(), epoch, time: Math.floor(Date.now()/1000), box: "opaque" };
  const reply = await request("request", viewer, { method: "POST", body: JSON.stringify(frame) });
  assert.equal(reply.status, 200);
  assert.deepEqual(await reply.json(), frame);
  const received = waitFor(ws, "message");
  const pending = request("request", viewer, { method: "POST", body: JSON.stringify(frame) });
  await received;
  const replaced = waitFor(ws, "close");
  const replacement = randomBytes(32).toString("hex");
  const next = (await request("socket", host, { headers: { ...headers, "X-Vela-Epoch": randomUUID(), "X-Vela-Viewer": hex(replacement) } })).webSocket;
  next.accept();
  assert.equal((await pending).status, 503);
  assert.equal((await replaced).code, 1000);
  // The old client finishes its close handshake after its successor is online.
  ws.close(1000);
  assert.equal((await request("status", viewer)).status, 401);
  const current = await request("status", replacement);
  assert.equal(current.status, 200);
  const nextFrame = { ...frame, epoch: (await current.json()).epoch };
  const forwarded = waitFor(next, "message");
  const call = request("request", replacement, { method: "POST", body: JSON.stringify(nextFrame) });
  next.send((await forwarded).data);
  assert.equal((await call).status, 200);
  const last = waitFor(next, "message");
  const interrupted = request("request", replacement, { method: "POST", body: JSON.stringify(nextFrame) });
  await last;
  const closed = waitFor(next, "close");
  next.close(1000);
  assert.equal((await closed).code, 1000);
  assert.equal((await interrupted).status, 503);
  assert.equal((await request("status", replacement)).status, 503);
});
