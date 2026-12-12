import { DurableObject } from "cloudflare:workers";
import initialSchema from "../migrations/001-registration.sql?raw";
import manifest from "../package.json";

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const hex = /^[0-9a-f]{64}$/;
const encoder = new TextEncoder();
const json = (value, status = 200) => Response.json(value, { status, headers: { "cache-control": "no-store" } });
const fail = (message, status) => json({ error: message }, status);
const digest = async value => new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(value)));
const asHex = bytes => Array.from(bytes, b => b.toString(16).padStart(2, "0")).join("");

async function sameSecret(value, saved) {
  return typeof saved === "string" && crypto.subtle.timingSafeEqual(await digest(value), await digest(saved));
}

async function limitedBody(request, max) {
  const reader = request.body?.getReader();
  if (!reader) return null;
  const decoder = new TextDecoder("utf-8", { fatal: true });
  let length = 0, result = "";
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) return JSON.parse(result + decoder.decode());
      length += value.length;
      if (length > max) { await reader.cancel(); return null; }
      result += decoder.decode(value, { stream: true });
    }
  } catch { return null; }
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (request.method === "GET" && url.pathname === "/version") return json({ version: manifest.version, protocol: 1 });
    const match = /^\/v1\/hosts\/([^/]+)\/(register|socket|status|request|ice)$/.exec(url.pathname);
    if (!match || !uuid.test(match[1]) || url.search || (request.headers.has("origin") && request.headers.get("origin") !== url.origin)) return fail("Unknown endpoint.", 404);
    if (!/^Bearer [0-9a-f]{64}$/.test(request.headers.get("Authorization") ?? "")) return fail("Unauthorized.", 401);
    return env.HOSTS.getByName(match[1]).fetch(request);
  }
};

export class HostRoom extends DurableObject {
  pending = new Map();
  async fetch(request) {
    const [, , , hostID, action] = new URL(request.url).pathname.split("/");
    const token = request.headers.get("Authorization")?.match(/^Bearer ([a-f0-9]{64})$/)?.[1];
    if (!token) return fail("Unauthorized.", 401);
    if (action === "register" && request.method === "POST") {
      const master = this.env.ENROLLMENT_SECRET;
      if (!master || !hex.test(master)) return fail("Enrollment is unavailable.", 503);
      const key = await crypto.subtle.importKey("raw", encoder.encode(master), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
      const expected = asHex(new Uint8Array(await crypto.subtle.sign("HMAC", key, encoder.encode(hostID))));
      if (!await sameSecret(token, expected)) return fail("Unauthorized.", 401);
      const body = await limitedBody(request, 512);
      if (!hex.test(body?.host ?? "") || !hex.test(body?.viewer ?? "") || body.host === body.viewer) return fail("Invalid registration.", 400);
      // Allocate persistent state only after authenticating the operator-issued enrollment.
      this.ctx.storage.transactionSync(() => {
        this.ctx.storage.sql.exec(initialSchema);
        this.ctx.storage.sql.exec("INSERT OR IGNORE INTO registration VALUES (1, ?, ?)", body.host, body.viewer);
      });
      const saved = this.registration();
      return saved.host === body.host ? json({ ok: true }) : fail("Registration already used.", 409);
    }
    const registration = this.registration();
    const hostOnly = action === "socket" || action === "ice";
    if (!registration || !await sameSecret(asHex(await digest(token)), hostOnly ? registration.host : registration.viewer)) return fail("Unauthorized.", 401);
    const socket = this.ctx.getWebSockets("host").find(ws => ws.readyState === WebSocket.OPEN);
    if (action === "socket" && request.method === "GET" && request.headers.get("upgrade")?.toLowerCase() === "websocket") {
      const epoch = request.headers.get("X-Vela-Epoch");
      const viewer = request.headers.get("X-Vela-Viewer");
      if (!hex.test(viewer ?? "")) return fail("Invalid viewer grant.", 400);
      if (!uuid.test(epoch ?? "")) return fail("Invalid epoch.", 400);
      if (socket) { this.finishPending(socket); socket.close(1000, "Reconnected"); }
      const pair = new WebSocketPair();
      if (viewer !== registration.viewer) this.ctx.storage.sql.exec("UPDATE registration SET viewer=? WHERE id=1", viewer);
      this.ctx.acceptWebSocket(pair[1], ["host"]);
      pair[1].serializeAttachment(epoch);
      return new Response(null, { status: 101, webSocket: pair[0] });
    }
    if (!socket) return fail("Host offline.", 503);
    if (action === "status" && request.method === "GET") return json({ epoch: socket.deserializeAttachment() });
    if (action === "ice" && request.method === "POST") {
      if (!this.env.TURN_KEY_ID || !this.env.TURN_KEY_TOKEN) return fail("TURN is not configured.", 503);
      const budget = this.ctx.storage.kv.get("turn-budget");
      const now = Date.now();
      const count = budget && now < budget.until ? budget.count : 0;
      if (count >= 16) return fail("Try again in one minute.", 429);
      this.ctx.storage.kv.put("turn-budget", { count: count + 1, until: count ? budget.until : now + 60000 });
      const url = "https://rtc.live.cloudflare.com/v1/turn/keys/" + encodeURIComponent(this.env.TURN_KEY_ID) + "/credentials/generate-ice-servers";
      const response = await fetch(url, { method: "POST", headers: { Authorization: "Bearer " + this.env.TURN_KEY_TOKEN, "Content-Type": "application/json" }, body: JSON.stringify({ ttl: 86400 }) });
      if (!response.ok) return fail("TURN credentials unavailable.", 502);
      const { iceServers } = await response.json();
      return json({ iceServers });
    }
    if (action !== "request" || request.method !== "POST") return fail("Unknown endpoint.", 404);
    const frame = await limitedBody(request, 300000);
    if (!uuid.test(frame?.id ?? "") || frame.epoch !== socket.deserializeAttachment() || typeof frame.box !== "string") return fail("Invalid session.", 409);
    if (this.pending.size >= 8 || this.pending.has(frame.id)) return fail("Host busy.", 429);
    return new Promise(resolve => {
      const finish = response => { clearTimeout(timer); this.pending.delete(frame.id); resolve(response); };
      const timer = setTimeout(() => finish(fail("Host timed out.", 504)), 20000);
      this.pending.set(frame.id, { socket, finish });
      try { socket.send(JSON.stringify(frame)); } catch { finish(fail("Host offline.", 503)); }
    });
  }

  registration() {
    const sql = this.ctx.storage.sql;
    if (!sql.exec("SELECT 1 FROM sqlite_master WHERE type='table' AND name='registration'").toArray().length) return null;
    return sql.exec("SELECT host, viewer FROM registration WHERE id=1").toArray()[0];
  }
  finishPending(socket) {
    for (const call of this.pending.values()) if (call.socket === socket) call.finish(fail("Host offline.", 503));
  }
  webSocketMessage(socket, message) {
    if (typeof message !== "string" || message.length > 2000000) { this.finishPending(socket); socket.close(1009, "Invalid response"); return; }
    try {
      const reply = JSON.parse(message);
      const call = this.pending.get(reply.id);
      if (call?.socket === socket) call.finish(json(reply));
    } catch { this.finishPending(socket); socket.close(1003, "Invalid response"); }
  }
  webSocketClose(socket, code) {
    this.finishPending(socket);
    // Hibernating sockets require an explicit reply to a received close frame.
    // Never echo reserved codes or client-provided text.
    if (socket.readyState === WebSocket.CLOSING && code !== 1006) socket.close(1000);
  }
  webSocketError(socket) { this.finishPending(socket); }
}
