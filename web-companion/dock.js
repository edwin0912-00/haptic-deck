// V8 Dock: one top dock for every mode (engine, EVE, WALL·E, DUO).
// Add it to any page served by web-companion/server.mjs with one line:
//   <script src="dock.js" data-active="eve"></script>
//
// Page -> dock:  V8Dock.setActive(id) · V8Dock.setPressure(0..1) · V8Dock.setSensor("↔ 12°")
// Dock -> page:  window events  v8dock:select {id} (cancelable) · v8dock:output {mode}
//                               v8dock:stop · v8dock:help · v8dock:lid {deg}
(() => {
  if (window.V8Dock) return;
  const script = document.currentScript;
  const BASE = new URL(".", script?.src || location.href);
  const url = (p) => new URL(p, BASE).href;

  const MODES = [
    { id: "engine", label: "ENGINE", href: "deck/", tip: "Двигун" },
    { id: "eve", label: "EVE", href: "./?c=eve", tip: "EVE" },
    { id: "walle", label: "WALL·E", href: "./?c=walle", tip: "WALL·E" },
    { id: "duo", label: "DUO", href: "./?c=duo", tip: "Разом" },
  ];
  const OUT_LABEL = { spk: "SPK", pad: "PAD", both: "SPK+PAD" };
  const OUT_TITLE = {
    spk: "Звук: динаміки цього пристрою",
    pad: "Звук: мотор трекпада на Mac із сервером",
    both: "Звук: динаміки і трекпад разом",
  };

  const st = {
    active: script?.dataset.active || "eve",
    out: localStorage.getItem("v8dock.out") || "spk",
    pressure: 0,
    pressureAt: 0,
    sensorText: "",
    lidDeg: null,
    deck: { up: false, running: false, rpm: 0, gear: null },
    pad: { available: false, on: false },
    needle: 0,
    lastPadPush: 0,
  };

  const host = document.createElement("v8-dock");
  const root = host.attachShadow({ mode: "open" });
  root.innerHTML = `
<style>
  :host{position:fixed;top:max(10px,env(safe-area-inset-top));left:50%;transform:translateX(-50%);z-index:2147483000;
    font:600 11px/1 ui-monospace,SFMono-Regular,Menlo,monospace;letter-spacing:.09em;color:#c9d2de;
    -webkit-user-select:none;user-select:none;max-width:calc(100vw - 12px);-webkit-tap-highlight-color:transparent}
  .bar{display:flex;align-items:center;gap:4px;padding:6px 8px;border-radius:24px;
    background:rgba(13,16,22,.66);-webkit-backdrop-filter:blur(20px) saturate(1.5);backdrop-filter:blur(20px) saturate(1.5);
    border:1px solid rgba(255,255,255,.09);
    box-shadow:0 12px 34px rgba(0,0,0,.5),inset 0 1px 0 rgba(255,255,255,.09);overflow:visible}
  .brand{width:8px;height:8px;border-radius:50%;margin:0 6px 0 6px;background:#3a4252;transition:background .3s,box-shadow .3s;flex:none}
  .brand.live{background:#ff7a2f;box-shadow:0 0 10px #ff7a2f}
  .chip{position:relative;display:flex;align-items:center;height:40px;min-width:40px;padding:0 2px;border:0;border-radius:15px;
    background:transparent;color:inherit;font:inherit;letter-spacing:inherit;cursor:pointer;flex:none;
    transform-origin:50% 0;transition:background .2s,transform .14s cubic-bezier(.2,.8,.2,1),opacity .3s}
  .chip canvas{width:36px;height:36px;display:block;flex:none}
  .chip .lbl{max-width:0;opacity:0;overflow:hidden;white-space:nowrap;padding:0;
    transition:max-width .3s cubic-bezier(.2,.8,.2,1),opacity .2s,padding .3s}
  .chip.on{background:rgba(255,255,255,.085);box-shadow:inset 0 1px 0 rgba(255,255,255,.08)}
  .chip.on .lbl{max-width:84px;opacity:1;padding:0 11px 0 5px}
  .chip.dim canvas{opacity:.45}
  .chip::after{content:"";position:absolute;left:50%;bottom:-3px;width:4px;height:4px;margin-left:-2px;border-radius:50%;
    background:var(--dot,#59c8ff);opacity:0;transition:opacity .2s}
  .chip.on::after{opacity:.9}
  .tip{position:absolute;top:48px;left:50%;transform:translateX(-50%);padding:5px 8px;border-radius:8px;white-space:nowrap;
    background:rgba(13,16,22,.9);border:1px solid rgba(255,255,255,.08);font-size:10px;opacity:0;pointer-events:none;transition:opacity .15s}
  @media (hover:hover){.chip:not(.on):hover .tip{opacity:1}.chip:hover{background:rgba(255,255,255,.06)}}
  .sep{width:1px;height:22px;background:rgba(255,255,255,.1);margin:0 4px;flex:none}
  .stat{display:flex;align-items:center;gap:6px;height:30px;padding:0 9px;border:0;border-radius:11px;flex:none;
    background:rgba(255,255,255,.045);color:inherit;font:inherit;font-size:10px;letter-spacing:inherit;font-variant-numeric:tabular-nums}
  button.stat{cursor:pointer;transition:background .2s,color .2s}
  @media (hover:hover){button.stat:hover{background:rgba(255,255,255,.1)}}
  .out.pad,.out.both{color:#ffb074;background:rgba(255,122,47,.16)}
  .stop{color:#ff6b6b;padding:0 10px}
  .ring{width:18px;height:18px;transform:rotate(-90deg)}
  .ring circle{fill:none;stroke-width:3}
  .ring .bg{stroke:rgba(255,255,255,.12)}
  .ring .fg{stroke:#59c8ff;stroke-linecap:round;stroke-dasharray:44;stroke-dashoffset:44;transition:stroke .2s}
  .hide{display:none!important}
  @media (max-width:560px){
    .chip.on .lbl{max-width:0;opacity:0;padding:0}
    .sens,.help{display:none}
    .bar{gap:2px;padding:5px 6px}
    .sep{margin:0 2px}
  }
</style>
<div class="bar" part="bar">
  <span class="brand"></span>
  <span class="modes" style="display:flex;gap:4px"></span>
  <span class="sep"></span>
  <span class="stat force" title="Сила натиску (Force Touch)">
    <svg class="ring" viewBox="0 0 18 18"><circle class="bg" cx="9" cy="9" r="7"/><circle class="fg" cx="9" cy="9" r="7"/></svg>
    <span class="pv">0</span>
  </span>
  <span class="stat sens hide" title="Датчики: кут кришки або нахил"></span>
  <button class="stat out" type="button"></button>
  <button class="stat stop" type="button" title="Тиша: зупинити весь звук" aria-label="Стоп">■</button>
  <button class="stat help" type="button" title="Жести" aria-label="Жести">?</button>
</div>`;

  const $ = (sel) => root.querySelector(sel);
  const modesEl = $(".modes");
  const chips = new Map();

  for (const m of MODES) {
    const b = document.createElement("button");
    b.type = "button";
    b.className = "chip";
    b.setAttribute("aria-label", m.label);
    b.innerHTML = `<canvas width="72" height="72"></canvas><span class="lbl">${m.label}</span><span class="tip">${m.tip}</span>`;
    b.style.setProperty("--dot", m.id === "engine" ? "#ff7a2f" : m.id === "walle" ? "#e9b44c" : "#59c8ff");
    b.addEventListener("click", () => select(m));
    modesEl.appendChild(b);
    chips.set(m.id, { el: b, ctx: b.querySelector("canvas").getContext("2d"), blink: 0, nextBlink: 1 + Math.random() * 3 });
  }

  function select(m) {
    const ev = new CustomEvent("v8dock:select", { detail: { id: m.id }, cancelable: true });
    const handled = !window.dispatchEvent(ev);
    if (handled) setActive(m.id);
    else location.href = url(m.href);
  }

  function setActive(id) {
    st.active = id;
    for (const [mid, c] of chips) c.el.classList.toggle("on", mid === id);
    const onEngine = id === "engine";
    $(".out").classList.toggle("hide", onEngine);
    $(".help").classList.toggle("hide", onEngine);
    if (!onEngine && st.out !== "spk") pushPad(true);
  }

  // ---- sound output switch (speakers / trackpad motor / both) ----
  function post(pathname, body) {
    return fetch(url(pathname), { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body ?? {}) })
      .then((r) => r.json()).catch(() => null);
  }
  function pushPad(force) {
    const now = performance.now();
    if (!force && now - st.lastPadPush < 4000) return;
    st.lastPadPush = now;
    post("c/out", { trackpad: st.out !== "spk", character: st.active === "engine" ? "duo" : st.active });
  }
  function renderOut() {
    const b = $(".out");
    b.textContent = OUT_LABEL[st.out];
    b.title = st.pad.available ? OUT_TITLE[st.out] : "Трекпад недоступний: немає nospeaker на сервері";
    b.className = `stat out ${st.out}${st.active === "engine" ? " hide" : ""}`;
  }
  function setOut(mode) {
    st.out = mode;
    localStorage.setItem("v8dock.out", mode);
    renderOut();
    pushPad(true);
    window.dispatchEvent(new CustomEvent("v8dock:output", { detail: { mode } }));
  }
  $(".out").addEventListener("click", () => {
    if (!st.pad.available) return setOut("spk");
    setOut(st.out === "spk" ? "pad" : st.out === "pad" ? "both" : "spk");
  });
  $(".stop").addEventListener("click", () => {
    post("c/stop");
    if (st.out !== "spk") { st.out = "spk"; localStorage.setItem("v8dock.out", "spk"); renderOut(); }
    window.dispatchEvent(new CustomEvent("v8dock:output", { detail: { mode: "spk" } }));
    window.dispatchEvent(new CustomEvent("v8dock:stop"));
  });
  $(".help").addEventListener("click", () => window.dispatchEvent(new CustomEvent("v8dock:help")));

  // ---- pressure ring ----
  function setPressure(p) {
    st.pressure = Math.min(1, Math.max(0, p || 0));
    st.pressureAt = performance.now();
  }
  let ownForceAt = 0;
  document.addEventListener("webkitmouseforcechanged", (e) => {
    // Safari on a Force Touch trackpad: 0..1 before the click, 1..2 click, up to 3 deep press.
    if (performance.now() - st.pressureAt < 300 && performance.now() - ownForceAt > 300) return; // the page reports its own value
    ownForceAt = performance.now();
    setPressure((e.webkitForce || 0) / 2.5);
  }, true);
  document.addEventListener("mouseup", () => { if (performance.now() - ownForceAt < 400) setPressure(0); }, true);

  function setSensor(text) { st.sensorText = text || ""; renderSensor(); }
  function renderSensor() {
    const el = $(".sens");
    const text = st.lidDeg != null ? `∠ ${Math.round(st.lidDeg)}°` : st.sensorText;
    el.textContent = text;
    el.classList.toggle("hide", !text);
  }

  // ---- live state from the server ----
  async function poll() {
    if (document.hidden) return;
    try {
      const r = await fetch(url("dock/state?lid=1"), { cache: "no-store" });
      const s = await r.json();
      st.deck = s.deck || st.deck;
      st.pad = s.pad || st.pad;
      const deg = s.lid?.deg ?? null;
      if (deg !== st.lidDeg) {
        st.lidDeg = deg;
        renderSensor();
        if (deg != null) window.dispatchEvent(new CustomEvent("v8dock:lid", { detail: { deg } }));
      }
      chips.get("engine").el.classList.toggle("dim", !st.deck.up);
      $(".brand").classList.toggle("live", Boolean(st.deck.running || st.pad.on));
      if (!st.pad.available && st.out !== "spk") { st.out = "spk"; }
      if (st.out !== "spk" && !st.pad.on && st.active !== "engine") pushPad(false);
      renderOut();
    } catch {
      chips.get("engine").el.classList.add("dim");
    }
  }

  // ---- tiny live icons ----
  const TAU = Math.PI * 2;
  function drawEngine(c, t) {
    const g = c.ctx; g.clearRect(0, 0, 72, 72); g.save(); g.translate(36, 39);
    const a0 = Math.PI * 0.75, sweep = Math.PI * 1.5;
    g.lineWidth = 5; g.lineCap = "round";
    g.strokeStyle = "rgba(255,255,255,.2)"; g.beginPath(); g.arc(0, 0, 22, a0, a0 + sweep * 0.78); g.stroke();
    g.strokeStyle = "#ff7a2f"; g.beginPath(); g.arc(0, 0, 22, a0 + sweep * 0.84, a0 + sweep); g.stroke();
    const target = st.deck.running ? Math.min(1, st.deck.rpm / 8000) : 0;
    st.needle += (target - st.needle) * 0.18;
    const jitter = st.deck.running ? Math.sin(t * 31) * 0.012 : 0;
    const a = a0 + sweep * (st.needle + jitter);
    g.strokeStyle = st.deck.running ? "#fff" : "rgba(255,255,255,.7)"; g.lineWidth = 4;
    g.beginPath(); g.moveTo(0, 0); g.lineTo(Math.cos(a) * 17, Math.sin(a) * 17); g.stroke();
    g.fillStyle = "#ff7a2f"; g.beginPath(); g.arc(0, 0, 4.5, 0, TAU); g.fill();
    g.restore();
  }
  function eveEye(g, x, y, open) {
    g.fillStyle = "#59c8ff"; g.shadowColor = "#59c8ff"; g.shadowBlur = 10;
    g.beginPath(); g.ellipse(x, y, 9.5, Math.max(1.2, 7 * open), 0, 0, TAU); g.fill(); g.shadowBlur = 0;
  }
  function walleEye(g, x, y, tilt, open) {
    g.save(); g.translate(x, y); g.rotate(tilt);
    g.fillStyle = "#b9862f"; g.beginPath(); g.roundRect(-13, -11, 26, 22, 9); g.fill();
    g.fillStyle = "#0b0d10"; g.beginPath(); g.arc(0, 0, 8, 0, TAU); g.fill();
    g.strokeStyle = "#7d8791"; g.lineWidth = 1.6; g.beginPath(); g.arc(0, 0, 5, 0, TAU); g.stroke();
    g.fillStyle = "rgba(255,255,255,.85)"; g.beginPath(); g.arc(-2.5, -2.5, 1.7, 0, TAU); g.fill();
    if (open < 0.95) { g.fillStyle = "#8a6220"; g.fillRect(-13, -11, 26, 22 * (1 - open)); }
    g.restore();
  }
  function blinkOf(c, t) {
    if (t > c.nextBlink) { c.blink = t; c.nextBlink = t + 2.2 + Math.random() * 4; }
    const d = t - c.blink;
    return d < 0.16 ? Math.abs(d - 0.08) / 0.08 : 1;
  }
  function drawEve(c, t) {
    const g = c.ctx; g.clearRect(0, 0, 72, 72);
    g.fillStyle = "#000"; g.beginPath(); g.roundRect(8, 20, 56, 32, 15); g.fill();
    g.strokeStyle = "rgba(89,200,255,.28)"; g.lineWidth = 1.5; g.stroke();
    const o = blinkOf(c, t);
    eveEye(g, 24, 36, o); eveEye(g, 48, 36, o);
  }
  function drawWalle(c, t) {
    const g = c.ctx; g.clearRect(0, 0, 72, 72);
    const o = blinkOf(c, t), sway = Math.sin(t * 0.9) * 0.05;
    walleEye(g, 22, 36, 0.2 + sway, o); walleEye(g, 50, 36, -0.2 + sway, o);
  }
  function drawDuo(c, t) {
    const g = c.ctx; g.clearRect(0, 0, 72, 72);
    const o = blinkOf(c, t);
    walleEye(g, 22, 38, 0.16, o);
    g.fillStyle = "#000"; g.beginPath(); g.roundRect(37, 24, 30, 26, 12); g.fill();
    eveEye(g, 52, 37, o);
  }
  const DRAW = { engine: drawEngine, eve: drawEve, walle: drawWalle, duo: drawDuo };

  let lastDraw = 0;
  function frame(ms) {
    requestAnimationFrame(frame);
    if (document.hidden || ms - lastDraw < 50) return;
    lastDraw = ms;
    const t = ms / 1000;
    for (const [id, c] of chips) DRAW[id](c, t);
    if (performance.now() - st.pressureAt > 600) st.pressure *= 0.8;
    const p = st.pressure;
    $(".fg").style.strokeDashoffset = String(44 * (1 - p));
    $(".fg").style.stroke = p > 0.62 ? "#ff7a2f" : "#59c8ff";
    $(".pv").textContent = String(Math.round(p * 100));
  }

  // ---- macOS-like magnification on hover ----
  const bar = $(".bar");
  if (matchMedia("(hover:hover)").matches) {
    bar.addEventListener("pointermove", (e) => {
      for (const c of chips.values()) {
        const r = c.el.getBoundingClientRect();
        const d = (e.clientX - (r.left + r.width / 2)) / 46;
        c.el.style.transform = `scale(${(1 + 0.3 * Math.exp(-d * d)).toFixed(3)})`;
      }
    });
    bar.addEventListener("pointerleave", () => { for (const c of chips.values()) c.el.style.transform = ""; });
  }

  function mount() {
    document.body.appendChild(host);
    if (script?.dataset.push === "1") document.body.style.paddingTop = "64px";
    setActive(st.active);
    renderOut();
    poll();
    setInterval(poll, 1000);
    requestAnimationFrame(frame);
  }
  if (document.body) mount(); else document.addEventListener("DOMContentLoaded", mount);

  window.V8Dock = {
    base: BASE,
    setActive,
    setPressure,
    setSensor,
    getOutput: () => st.out,
    post,
  };
})();
