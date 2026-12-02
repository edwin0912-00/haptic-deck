// V8 Companion: small standalone web app (EVE / WALL·E / DUO) + shared top dock.
// No dependencies. Run: node web-companion/server.mjs   (PORT=38920 by default)
//
// What it serves
//   /                 the companion stage (index.html)
//   /dock.js          the shared top dock (one <script> tag works on any page)
//   /dock/state       live data for the dock: engine deck, lid angle, sound output
//   /c/out|cue|touch  optional bridge to the real trackpad motor (nospeaker --companion)
//   /deck/  + /api/*  the engine web deck (web-deck/server.mjs) proxied under the same origin,
//                     with the dock injected, so one dock covers every mode

import { execFile, spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import http from "node:http";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.PORT ?? 38920);
const HOST = process.env.HOST ?? "127.0.0.1";
const DECK_PORT = Number(process.env.DECK_PORT ?? 38910);
const CHARACTERS = new Set(["eve", "walle", "duo"]);
const PAD_CUES = new Set(["greet", "giggle", "crunch", "scan", "blip"]);

function resolveBinary() {
  if (process.env.NOSPEAKER_BIN) return existsSync(process.env.NOSPEAKER_BIN) ? process.env.NOSPEAKER_BIN : null;
  const candidates = [
    path.resolve(__dirname, "../nospeaker/nospeaker"),
    path.resolve(__dirname, "../bb-plugin-v8-deck/bin/nospeaker"),
  ];
  return candidates.find((c) => existsSync(c)) ?? null;
}

// ---------- trackpad bridge (one child, one owner of the motor) ----------

let pad = null; // { child, character }
let padError = null;
const lid = { deg: null, at: 0, wantedUntil: 0, busy: false };

function stopPad() {
  if (!pad) return;
  const { child } = pad;
  pad = null;
  try {
    if (child.stdin.writable) child.stdin.write("stop\n");
    child.stdin.end();
  } catch {}
  setTimeout(() => { if (child.exitCode === null) child.kill("SIGTERM"); }, 400);
}

function startPad(character) {
  const bin = resolveBinary();
  if (!bin) { padError = "nospeaker binary not found (build ../nospeaker first)"; return false; }
  if (pad && pad.character === character) return true;
  if (pad) { sendPad(character); pad.character = character; return true; }
  padError = null;
  const child = spawn(bin, ["--companion", character], { stdio: ["pipe", "pipe", "pipe"] });
  pad = { child, character };
  let buf = "";
  child.stdout.on("data", (chunk) => {
    buf += chunk.toString("utf8");
    const lines = buf.split("\n");
    buf = lines.pop() ?? "";
    for (const line of lines) {
      const m = line.match(/lid -> ([\d.]+)/);
      if (m) { lid.deg = Number(m[1]); lid.at = Date.now(); }
    }
  });
  child.stderr.on("data", (chunk) => { padError = chunk.toString("utf8").trim().slice(0, 300) || padError; });
  child.on("exit", () => { if (pad && pad.child === child) pad = null; });
  child.on("error", (err) => { padError = err.message; if (pad && pad.child === child) pad = null; });
  return true;
}

function sendPad(line) {
  if (!pad || !pad.child.stdin.writable) return;
  try { pad.child.stdin.write(`${line}\n`); } catch {}
}

function pollLid() {
  const bin = resolveBinary();
  if (!bin || lid.busy || pad || Date.now() > lid.wantedUntil) return;
  lid.busy = true;
  execFile(bin, ["--sensors", "--json"], { timeout: 3000 }, (err, stdout) => {
    lid.busy = false;
    if (err) return;
    try {
      const parsed = JSON.parse(stdout.trim());
      const deg = parsed?.lid?.angleDeg;
      if (typeof deg === "number") { lid.deg = deg; lid.at = Date.now(); }
    } catch {}
  });
}
setInterval(pollLid, 1200).unref();

// ---------- engine deck (another small server), reached through this origin ----------

const deck = { up: false, state: null, at: 0, busy: false };

function deckRequest(method, pathname, body, timeoutMs = 600) {
  return new Promise((resolve) => {
    const payload = body ? JSON.stringify(body) : null;
    const req = http.request(
      { host: "127.0.0.1", port: DECK_PORT, path: pathname, method, timeout: timeoutMs,
        headers: payload ? { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(payload) } : {} },
      (res) => {
        let data = "";
        res.on("data", (c) => { data += c; });
        res.on("end", () => { try { resolve(JSON.parse(data)); } catch { resolve(null); } });
      },
    );
    req.on("timeout", () => { req.destroy(); resolve(null); });
    req.on("error", () => resolve(null));
    if (payload) req.write(payload);
    req.end();
  });
}

async function refreshDeck() {
  if (deck.busy || Date.now() - deck.at < 900) return;
  deck.busy = true;
  const s = await deckRequest("GET", "/api/state");
  deck.busy = false;
  deck.at = Date.now();
  deck.up = Boolean(s);
  deck.state = s;
}

function proxyToDeck(req, res, targetPath, { injectDock = false } = {}) {
  const upstream = http.request(
    { host: "127.0.0.1", port: DECK_PORT, path: targetPath, method: req.method,
      headers: { ...req.headers, host: `127.0.0.1:${DECK_PORT}` } },
    (up) => {
      if (!injectDock) {
        res.writeHead(up.statusCode ?? 502, up.headers);
        up.pipe(res);
        return;
      }
      let html = "";
      up.setEncoding("utf8");
      up.on("data", (c) => { html += c; });
      up.on("end", () => {
        // Relative paths, so the page also works when this server is shared under a sub-path.
        const tag = `<script src="../dock.js" data-active="engine" data-push="1"></script>`;
        html = html.replaceAll(`"/api/`, `"../api/`);
        const out = html.includes("</body>") ? html.replace("</body>", `${tag}</body>`) : html + tag;
        res.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" });
        res.end(out);
      });
    },
  );
  upstream.on("error", () => {
    if (res.headersSent) return res.end();
    if (injectDock) {
      res.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" });
      res.end(deckOfflinePage());
    } else {
      json(res, 502, { ok: false, error: "engine deck is not running" });
    }
  });
  req.pipe(upstream);
}

function deckOfflinePage() {
  return `<!doctype html><html lang="uk"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>V8 Deck · offline</title><style>html,body{height:100%;margin:0;background:#07090d;color:#aeb7c4;font:14px/1.5 ui-monospace,SFMono-Regular,Menlo,monospace}
main{height:100%;display:grid;place-items:center;text-align:center;padding:24px}code{color:#ff8a3d}</style></head>
<body><main><div><div style="font-size:42px;opacity:.5">⏻</div><p>Двигунова дека не запущена.</p><p>Запусти: <code>node web-deck/server.mjs</code></p></div></main>
<script src="../dock.js" data-active="engine"></script></body></html>`;
}

// ---------- http ----------

function json(res, status, data) {
  const body = JSON.stringify(data);
  res.writeHead(status, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
  res.end(body);
}

function readJsonBody(req) {
  return new Promise((resolve) => {
    let data = "";
    req.on("data", (c) => { data += c; if (data.length > 8192) req.destroy(); });
    req.on("end", () => { try { resolve(data ? JSON.parse(data) : {}); } catch { resolve({}); } });
    req.on("error", () => resolve({}));
  });
}

function sendFile(res, name, type) {
  try {
    res.writeHead(200, { "Content-Type": type, "Cache-Control": "no-store" });
    res.end(readFileSync(path.join(__dirname, name)));
  } catch {
    json(res, 404, { ok: false, error: `${name} missing` });
  }
}

const clamp01 = (v) => Math.min(1, Math.max(0, Number(v) || 0));

const ICON_SVG = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512"><rect width="512" height="512" rx="112" fill="#0a0d13"/>
<rect x="76" y="166" width="360" height="180" rx="84" fill="#000" stroke="#1d2a3a" stroke-width="6"/>
<ellipse cx="186" cy="256" rx="50" ry="36" fill="#59c8ff"/><ellipse cx="326" cy="256" rx="50" ry="36" fill="#59c8ff"/></svg>`;

const MANIFEST = {
  name: "V8 Companion", short_name: "Companion", start_url: "./", scope: "./", display: "standalone",
  background_color: "#07090d", theme_color: "#07090d",
  icons: [{ src: "icon.svg", sizes: "any", type: "image/svg+xml", purpose: "any" }],
};

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url ?? "/", `http://${HOST}:${PORT}`);
  const p = url.pathname;

  if (req.method === "GET") {
    if (p === "/" || p === "/index.html") return sendFile(res, "index.html", "text/html; charset=utf-8");
    if (p === "/dock.js") return sendFile(res, "dock.js", "text/javascript; charset=utf-8");
    if (p === "/icon.svg" || p === "/favicon.ico") { res.writeHead(200, { "Content-Type": "image/svg+xml" }); return res.end(ICON_SVG); }
    if (p === "/manifest.webmanifest") { res.writeHead(200, { "Content-Type": "application/manifest+json" }); return res.end(JSON.stringify(MANIFEST)); }
    if (p === "/dock/state") {
      if (url.searchParams.get("lid") === "1") lid.wantedUntil = Date.now() + 5000;
      refreshDeck();
      const s = deck.state;
      return json(res, 200, {
        ok: true,
        deck: { up: deck.up, running: Boolean(s?.running), mode: s?.mode ?? null, rpm: Number(s?.rpm ?? 0), gear: s?.gear ?? null, engineId: s?.engineId ?? null },
        lid: { deg: Date.now() - lid.at < 6000 ? lid.deg : null },
        pad: { available: Boolean(resolveBinary()), on: Boolean(pad), character: pad?.character ?? null, error: padError },
      });
    }
    if (p === "/deck" || p === "/deck/") return proxyToDeck(req, res, "/", { injectDock: true });
    if (p.startsWith("/api/")) return proxyToDeck(req, res, p + url.search);
  }

  if (req.method === "POST") {
    if (p.startsWith("/api/")) {
      // The deck is about to use the motor: release our companion child first (single owner).
      if (/^\/api\/(start|preset|companion|blip|signal)$/.test(p)) stopPad();
      return proxyToDeck(req, res, p + url.search);
    }
    const body = await readJsonBody(req);
    if (p === "/c/out") {
      const character = CHARACTERS.has(body.character) ? body.character : "duo";
      if (body.trackpad) {
        await refreshDeck();
        if (deck.up && deck.state?.running) await deckRequest("POST", "/api/kill", {});
        const ok = startPad(character);
        return json(res, ok ? 200 : 500, { ok, on: Boolean(pad), error: padError });
      }
      stopPad();
      return json(res, 200, { ok: true, on: false });
    }
    if (p === "/c/cue") {
      const cue = String(body.cue ?? "");
      if (pad && PAD_CUES.has(cue)) sendPad(cue);
      return json(res, 200, { ok: true, on: Boolean(pad) });
    }
    if (p === "/c/touch") {
      if (pad) {
        const pressure = body.down ? Math.max(0.03, clamp01(body.p)) : 0;
        sendPad(`touch ${clamp01(body.x).toFixed(3)} ${clamp01(body.y).toFixed(3)} ${pressure.toFixed(3)}`);
      }
      return json(res, 200, { ok: true, on: Boolean(pad) });
    }
    if (p === "/c/stop") {
      stopPad();
      await refreshDeck();
      if (deck.up) await deckRequest("POST", "/api/kill", {});
      return json(res, 200, { ok: true });
    }
  }

  return json(res, 404, { ok: false, error: "Not found" });
});

function shutdown() {
  stopPad();
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 600).unref();
}
process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);

server.listen(PORT, HOST, () => {
  console.log(`V8 Companion on http://${HOST}:${PORT}  (nospeaker=${resolveBinary() ?? "missing"}, deck=:${DECK_PORT})`);
});
