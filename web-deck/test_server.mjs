import assert from "node:assert/strict";

const BASE = process.env.HAPTIC_DECK_URL ?? "http://127.0.0.1:38910";
const post = async (path, body) => {
  const res = await fetch(`${BASE}${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  assert.equal(res.status, 200, `${path} status`);
  return res.json();
};

const htmlRes = await fetch(`${BASE}/`);
assert.equal(htmlRes.status, 200, "GET / status");
const html = await htmlRes.text();
assert.ok(html.includes("HapticDeck"), "Minimalist cockpit title present");
assert.ok(html.includes("WebSynth"), "Browser SPK WebAudio fallback present");

const health = await (await fetch(`${BASE}/api/health`)).json();
assert.equal(health.ok, true);
assert.equal(health.sensorsStream, true);

const initial = await (await fetch(`${BASE}/api/state`)).json();
assert.equal(initial.standbyHaptics, false, "Standby Silence Guarantee: default OFF");
assert.equal(initial.lidMode, "auto", "Auto lid detection enabled by default");
assert.equal(initial.gyroActive, true, "Gyro corner load active by default");
const cats = new Set(initial.engines.map((e) => e.category));
for (const c of ["V8 & W8", "V10", "V12 & W12", "4-5 cyl", "6 cyl & Rotary"]) {
  assert.ok(cats.has(c), `Category ${c} must exist in engines`);
}

const spk = await post("/api/audio-out", { audioOut: "spk" });
assert.equal(spk.audioOut, "spk");
const pad = await post("/api/audio-out", { audioOut: "pad" });
assert.equal(pad.audioOut, "pad");

const shOn = await post("/api/standby-haptics", { enabled: true });
assert.equal(shOn.standbyHaptics, true);
const shOff = await post("/api/standby-haptics", { enabled: false });
assert.equal(shOff.standbyHaptics, false);

const sim = await post("/api/simulate-everyday", { scenario: "gyro-tilt" });
assert.equal(sim.everydayLog[0].kind, "gyro-tilt");

const gp = await post("/api/gyro-pad", { enabled: true, style: "twitter", source: "hybrid", rangeDeg: 18, stepDeg: 2 });
assert.equal(gp.mode, "gyro-pad");
assert.equal(gp.gyroPad.style, "twitter");
assert.equal(gp.gyroPad.rangeDeg, 18);

const anc = await post("/api/gyro-pad-anchor", { roll: 1.5, pitch: -2.0 });
assert.equal(anc.gyroPad.anchor.roll, 1.5);
assert.equal(anc.gyroPad.anchor.pitch, -2.0);

const gpOff = await post("/api/gyro-pad", { enabled: false });
assert.equal(gpOff.mode, "stopped");
await post("/api/kill", {});

console.log("WEB-DECK SERVER SELF-TEST PASSED");
