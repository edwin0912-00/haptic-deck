import { execFile, spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.PORT ?? 38910);
const HOST = process.env.HOST ?? "127.0.0.1";

const ENGINE_SPECS = [
  { id: "muscle-v8", name: "Old Muscle V8 (Cross-Plane)", shortName: "Muscle V8", category: "V8 & W8", cylinders: 8, layout: "v", bankAngleDeg: 90, firingDeg: [0, 90, 180, 270, 360, 450, 540, 630], intervalLabel: "90° Cross-Plane Lope", defaultIdleHz: 54, maxRpm: 5800, pitchScale: 1.0, specNote: "90° V8 · кулачкове «буль-буль»" },
  { id: "bmw-b48", name: "BMW X3 30i (B48 2.0T)", shortName: "BMW X3 B48", category: "4-5 cyl", cylinders: 4, layout: "inline", bankAngleDeg: 0, firingDeg: [0, 180, 360, 540], intervalLabel: "180° Even I4 · TwinScroll", defaultIdleHz: 60, maxRpm: 6800, pitchScale: 1.15, specNote: "B48B20 · 4 цил · ~258–270 к.с." },
  { id: "v4-90", name: "V4 90° (Ducati / Fulvia)", shortName: "V4 90°", category: "4-5 cyl", cylinders: 4, layout: "v", bankAngleDeg: 90, firingDeg: [0, 180, 270, 450], intervalLabel: "180° / 90° / 180° / 270° Odd", defaultIdleHz: 62, maxRpm: 7800, pitchScale: 1.12, specNote: "90° V4 · нерівномірний спалах" },
  { id: "boxer-h4", name: "Subaru Boxer H4 (EJ25)", shortName: "Boxer H4", category: "4-5 cyl", cylinders: 4, layout: "boxer", bankAngleDeg: 180, firingDeg: [0, 180, 360, 540], intervalLabel: "180° Boxer · UEL Rumble", defaultIdleHz: 54, maxRpm: 7000, pitchScale: 0.96, specNote: "180° опозитник · нерівна випускна" },
  { id: "audi-i5", name: "Audi 2.5 TFSI (Inline-5)", shortName: "Audi I5", category: "4-5 cyl", cylinders: 5, layout: "inline", bankAngleDeg: 0, firingDeg: [0, 144, 288, 432, 576], intervalLabel: "144° Even I5 (2.5-Order)", defaultIdleHz: 60, maxRpm: 7400, pitchScale: 1.22, specNote: "1-2-4-5-3 · фірмовий рик 5 цил" },
  { id: "vw-vr5", name: "VW VR5 (15° Staggered V5)", shortName: "VW VR5", category: "4-5 cyl", cylinders: 5, layout: "v", bankAngleDeg: 15, firingDeg: [0, 129, 288, 417, 576], intervalLabel: "129° / 159° VR5 Stagger", defaultIdleHz: 56, maxRpm: 6600, pitchScale: 1.12, specNote: "15° вузький розвал · VR5" },
  { id: "v6-60", name: "V6 60° (Nissan VQ / Busso)", shortName: "V6 60°", category: "6 cyl & Rotary", cylinders: 6, layout: "v", bankAngleDeg: 60, firingDeg: [0, 120, 240, 360, 480, 600], intervalLabel: "120° Even V6", defaultIdleHz: 58, maxRpm: 7400, pitchScale: 1.2, specNote: "60° V6 · чистий трубний тембр" },
  { id: "v6-90-odd", name: "V6 90° Odd-Fire (PRV)", shortName: "V6 Odd", category: "6 cyl & Rotary", cylinders: 6, layout: "v", bankAngleDeg: 90, firingDeg: [0, 90, 240, 330, 480, 570], intervalLabel: "90° / 150° Odd-Fire V6", defaultIdleHz: 54, maxRpm: 6400, pitchScale: 1.04, specNote: "90° V6 · асиметричний такт" },
  { id: "bmw-i6", name: "BMW B58 / 2JZ-GTE (Inline-6)", shortName: "I6 B58/2JZ", category: "6 cyl & Rotary", cylinders: 6, layout: "inline", bankAngleDeg: 0, firingDeg: [0, 120, 240, 360, 480, 600], intervalLabel: "120° Balanced I6", defaultIdleHz: 56, maxRpm: 7500, pitchScale: 1.26, specNote: "Рядна шістка · ідеальний баланс" },
  { id: "rotary-13b", name: "Mazda 13B Rotary (Bridgeport)", shortName: "Rotary 13B", category: "6 cyl & Rotary", cylinders: 3, layout: "rotary", bankAngleDeg: 0, firingDeg: [0, 120, 240], intervalLabel: "120° Rotor · Brap-Brap", defaultIdleHz: 68, maxRpm: 9000, pitchScale: 1.48, specNote: "Ванкель · роторні «брап-брап»" },
  { id: "audi-a8-v8", name: "Audi A8 V8 (4.0 TFSI)", shortName: "Audi A8 V8", category: "V8 & W8", cylinders: 8, layout: "v", bankAngleDeg: 90, firingDeg: [0, 90, 180, 270, 360, 450, 540, 630], intervalLabel: "90° Cross-Plane BiTurbo", defaultIdleHz: 52, maxRpm: 6500, pitchScale: 1.02, specNote: "90° V8 BiTurbo · стриманий бас" },
  { id: "flat-v8", name: "Flat-Plane V8 (Ferrari 458)", shortName: "Flat-Plane V8", category: "V8 & W8", cylinders: 8, layout: "v", bankAngleDeg: 90, firingDeg: [0, 90, 180, 270, 360, 450, 540, 630], intervalLabel: "90° Flat-Plane 180° Crank", defaultIdleHz: 66, maxRpm: 8800, pitchScale: 1.38, specNote: "Плоский колінвал · високий віск" },
  { id: "vw-w8", name: "VW Passat W8 (4.0L W8)", shortName: "Passat W8", category: "V8 & W8", cylinders: 8, layout: "w", bankAngleDeg: 72, firingDeg: [0, 75, 180, 255, 360, 435, 540, 615], intervalLabel: "75° / 105° W8 Stagger", defaultIdleHz: 58, maxRpm: 6800, pitchScale: 1.15, specNote: "Два VR4 під 72° · рідкісний W8" },
  { id: "gallardo-1", name: "Lamborghini Gallardo 1 (5.0L Even)", shortName: "Gallardo 5.0", category: "V10", cylinders: 10, layout: "v", bankAngleDeg: 90, firingDeg: [0, 72, 144, 216, 288, 360, 432, 504, 576, 648], intervalLabel: "72° Even-Fire (18° Split-Pin)", defaultIdleHz: 66, maxRpm: 8400, pitchScale: 1.44, specNote: "2003–2008 · рівні 72° · F1 виск" },
  { id: "gallardo-2", name: "Lamborghini Gallardo 2 LP560 (5.2L Odd)", shortName: "Gallardo 5.2", category: "V10", cylinders: 10, layout: "v", bankAngleDeg: 90, firingDeg: [0, 54, 144, 198, 288, 342, 432, 486, 576, 630], intervalLabel: "54° / 90° Odd-Fire (Shared Pin)", defaultIdleHz: 62, maxRpm: 8600, pitchScale: 1.36, specNote: "2008+ LP560 · не в такт 54°/90°" },
  { id: "audi-s8-v10", name: "Audi S8 V10 (5.2 FSI Odd)", shortName: "Audi S8 V10", category: "V10", cylinders: 10, layout: "v", bankAngleDeg: 90, firingDeg: [0, 54, 144, 198, 288, 342, 432, 486, 576, 630], intervalLabel: "54° / 90° Odd-Fire V10", defaultIdleHz: 58, maxRpm: 7200, pitchScale: 1.18, specNote: "5.2 FSI · глибший баритон 54°/90°" },
  { id: "viper-v10", name: "Dodge Viper V10 (8.4L Odd)", shortName: "Viper V10", category: "V10", cylinders: 10, layout: "v", bankAngleDeg: 90, firingDeg: [0, 54, 144, 198, 288, 342, 432, 486, 576, 630], intervalLabel: "54° / 90° Odd-Fire 8.4L", defaultIdleHz: 48, maxRpm: 6200, pitchScale: 0.84, specNote: "8.4L OHV · брутальний 54°/90°" },
  { id: "audi-a8-w12", name: "Audi A8 W12 (6.3 FSI)", shortName: "Audi A8 W12", category: "V12 & W12", cylinders: 12, layout: "w", bankAngleDeg: 72, firingDeg: [0, 52.5, 120, 172.5, 240, 292.5, 360, 412.5, 480, 532.5, 600, 652.5], intervalLabel: "52.5° / 67.5° W12 Turbine", defaultIdleHz: 56, maxRpm: 6800, pitchScale: 1.24, specNote: "Два VR6 під 72° · оксамитова тяга" },
  { id: "v12-60", name: "60° V12 (Lambo / Ferrari)", shortName: "V12 60°", category: "V12 & W12", cylinders: 12, layout: "v", bankAngleDeg: 60, firingDeg: [0, 60, 120, 180, 240, 300, 360, 420, 480, 540, 600, 660], intervalLabel: "60° Even-Fire V12", defaultIdleHz: 68, maxRpm: 8800, pitchScale: 1.56, specNote: "60° V12 · чистий крик суперкара" },
];

const ENGINE_MAP = new Map(ENGINE_SPECS.map((s) => [s.id, s]));

function resolveBinary() {
  const candidates = [
    path.resolve(__dirname, "../nospeaker/nospeaker"),
    path.resolve(__dirname, "../bb-plugin-v8-deck/bin/nospeaker"),
  ];
  for (const c of candidates) {
    if (existsSync(c)) return c;
  }
  return candidates[0];
}

function sampleCpu() {
  let idle = 0;
  let total = 0;
  for (const c of os.cpus()) {
    idle += c.times.idle;
    total += c.times.user + c.times.nice + c.times.sys + c.times.idle + c.times.irq;
  }
  return { idle, total };
}

function engineForAgentCount(n) {
  if (n <= 4) return "bmw-b48";
  if (n === 5) return "audi-i5";
  if (n === 6) return "bmw-i6";
  if (n <= 8) return "muscle-v8";
  if (n <= 10) return "gallardo-2";
  return "v12-60";
}

const state = {
  running: false,
  mode: "stopped",
  engineId: ENGINE_SPECS[0].id,
  idleHz: ENGINE_SPECS[0].defaultIdleHz,
  gas: 0,
  boost: 0,
  effectiveHz: ENGINE_SPECS[0].defaultIdleHz,
  rpm: 0,
  gear: 1,
  gearMode: "auto",
  fsmState: "OFF",
  bankL: 0,
  bankR: 0,
  shiftFlash: false,
  mixer: {
    tick: { gain: 1, muted: false },
    fundamental: { gain: 1, muted: false },
    h2: { gain: 1, muted: false },
    h3: { gain: 1, muted: false },
    turbo: { gain: 1, muted: false },
    overrun: { gain: 1, muted: false },
    master: { gain: 1, muted: false },
  },
  cpuAuto: false,
  cpuLoad: 0,
  agentsMode: false,
  activeAgents: 0,
  companion: null,
  lastCompanionAction: null,
  labKind: null,
  labState: null,
  lidMode: "auto",
  lidZeroDeg: null,
  gyroActive: true,
  everydayAuto: true,
  standbyHaptics: false,
  audioOut: "pad",
  gyroStats: { load: 0, bias: 0 },
  gyroPad: {
    enabled: false,
    source: "hybrid",
    style: "twitter",
    rangeDeg: 14,
    deadzoneDeg: 1.8,
    stepDeg: 2.5,
    motionSens: 1.0,
    intensity: 0.75,
    hysteresis: 0.68,
    anchor: { roll: 0, pitch: 0 },
    distanceDeg: 0,
    progress: 0,
    motionScore: 0,
    latched: false,
    lastNotch: -1,
    lastEvent: null,
  },
  power: { onAC: true, percent: 100, source: "Checking..." },
  everydayLog: [],
  sensorsEnabled: true,
  sensors: {
    lid: { connected: false, angleDeg: null, vel: 0 },
    touch: { devices: 0, down: false, x: 0.5, y: 0.5, size: 0 },
    imu: { active: false, roll: 0, pitch: 0, ax: 0, ay: 0, az: -1, gx: 0, gy: 0, gz: 0 },
    updatedAt: 0,
  },
  touch: { down: false, x: 0.5, y: 0.5, pressure: 0 },
  external: false,
  lastError: null,
};

let activeChild = null;
let childToken = 0;
let killSafetyTimer = null;
let sensorChild = null;
let sensorRestartTimer = null;
let powerTimer = null;
let lastSensorBroadcastMs = 0;
let lastHwLidSentMs = 0;
let lastHwTiltSentMs = 0;
let lastHwTouchDown = false;
let hwForceHoldSinceMs = 0;
let prevHwForceClick = false;
let lastHwBoostSent = -1;
let lastEngineTiltSent = 0;
let lastLidAutoGas = 0;
let lastLidAutoActionMs = 0;
let prevLidDeg = null;
let lastCordTriggerMs = 0;
let prevImuAccel = null;
let lastImuKnockMs = 0;
let lastTiltEventMs = 0;
let lastKnownAC = null;
let lastKnownBattery = null;
let simTiltOverride = null;
let gyroPadPrevRoll = null;
let gyroPadPrevPitch = null;
let gyroPadPrevMs = 0;
let gyroPadMotionEma = 0;
let gyroPadLastGeigerMs = 0;
let gyroPadLastPulseMs = 0;
let gyroPadLastSseMs = 0;
let cpuTimer = null;
let agentsTimer = null;
let prevCpu = sampleCpu();
let lowCpuStreak = 0;
const sseClients = new Set();

function sseBroadcast(event, data) {
  const payload = `event: ${event}\ndata: ${JSON.stringify(data)}\n\n`;
  for (const res of sseClients) {
    try {
      res.write(payload);
    } catch {
      sseClients.delete(res);
    }
  }
}

function snapshotState() {
  const spec = ENGINE_MAP.get(state.engineId) ?? ENGINE_SPECS[0];
  return {
    ...state,
    running: activeChild !== null && state.mode !== "stopped",
    fsmState: activeChild === null ? "OFF" : state.fsmState,
    spec,
  };
}

function broadcastState() {
  const snap = snapshotState();
  sseBroadcast("state", snap);
  return snap;
}

function sendLive(cmd) {
  if (activeChild && (state.mode === "engine-live" || state.mode === "companion" || state.mode === "lab" || state.mode === "gyro-pad")) {
    try {
      if (activeChild.stdin.writable) activeChild.stdin.write(`${cmd}\n`);
    } catch {
      // ignore
    }
  }
}

function stopChild(graceful = true) {
  if (killSafetyTimer) {
    clearTimeout(killSafetyTimer);
    killSafetyTimer = null;
  }
  const child = activeChild;
  if (!child) {
    state.running = false;
    state.mode = "stopped";
    state.fsmState = "OFF";
    state.gas = 0;
    state.rpm = 0;
    state.companion = null;
    state.gyroPad.enabled = false;
    state.gyroPad.latched = false;
    return;
  }
  if (graceful && state.mode === "engine-live") {
    state.fsmState = "STOPPING";
    state.gas = 0;
    const tok = childToken;
    try {
      if (!child.killed && child.stdin.writable) child.stdin.write("stop\n");
    } catch {}
    killSafetyTimer = setTimeout(() => {
      if (tok === childToken && activeChild === child) {
        stopChild(false);
        broadcastState();
      }
    }, 2400);
    return;
  }
  childToken += 1;
  activeChild = null;
  state.running = false;
  state.mode = "stopped";
  state.fsmState = "OFF";
  state.gas = 0;
  state.rpm = 0;
  state.companion = null;
  state.gyroPad.enabled = false;
  state.gyroPad.latched = false;
  state.bankL = 0;
  state.bankR = 0;
  state.shiftFlash = false;
  try {
    if (!child.killed && child.stdin.writable) {
      child.stdin.write("kill\n");
      child.stdin.end();
    }
  } catch {}
  try {
    child.kill("SIGTERM");
  } catch {}
}

function spawnNospeaker(args, nextMode) {
  stopChild(false);
  state.lastError = null;
  const bin = resolveBinary();
  if (!existsSync(bin)) {
    state.lastError = `Binary not found: ${bin}`;
    return broadcastState();
  }
  const tok = ++childToken;
  const fullArgs = state.external ? [...args, "--external"] : args;
  const child = spawn(bin, fullArgs, { stdio: ["pipe", "pipe", "pipe"] });
  activeChild = child;
  state.running = true;
  state.mode = nextMode;
  state.fsmState = nextMode === "engine-live" ? "CRANKING" : "IDLE";

  let buf = "";
  child.stdout.setEncoding("utf8");
  child.stdout.on("data", (chunk) => {
    if (tok !== childToken) return;
    if (nextMode !== "engine-live" && nextMode !== "lab") return;
    buf += chunk;
    let nl = buf.indexOf("\n");
    while (nl !== -1) {
      const line = buf.slice(0, nl).trim();
      buf = buf.slice(nl + 1);
      if (line.startsWith("{")) {
        try {
          const obj = JSON.parse(line);
          if (nextMode === "engine-live") {
            state.rpm = Math.round(obj.rpm);
            state.effectiveHz = Math.round(obj.hz);
            if (typeof obj.gear === "number") state.gear = obj.gear;
            if (obj.gearMode) state.gearMode = obj.gearMode;
            if (obj.fsmState) state.fsmState = obj.fsmState;
            if (typeof obj.boost === "number") state.boost = obj.boost;
            if (typeof obj.bankL === "number") state.bankL = obj.bankL;
            if (typeof obj.bankR === "number") state.bankR = obj.bankR;
            if (typeof obj.shiftFlash === "boolean") state.shiftFlash = obj.shiftFlash;
            sseBroadcast("tick", obj);
          } else if (nextMode === "lab") {
            state.labState = obj;
            sseBroadcast("lab", obj);
          }
        } catch {}
      }
      nl = buf.indexOf("\n");
    }
  });

  let errBuf = "";
  child.stderr.setEncoding("utf8");
  child.stderr.on("data", (d) => (errBuf += d));

  child.on("error", (err) => {
    if (tok !== childToken) return;
    activeChild = null;
    state.running = false;
    state.mode = "stopped";
    state.fsmState = "OFF";
    state.lastError = err.message;
    broadcastState();
  });

  child.on("exit", (code) => {
    if (tok !== childToken) return;
    if (killSafetyTimer) {
      clearTimeout(killSafetyTimer);
      killSafetyTimer = null;
    }
    activeChild = null;
    state.running = false;
    state.mode = "stopped";
    state.fsmState = "OFF";
    state.gas = 0;
    state.rpm = 0;
    state.companion = null;
    state.labKind = null;
    state.labState = null;
    state.bankL = 0;
    state.bankR = 0;
    state.shiftFlash = false;
    if (code !== null && code !== 0) {
      state.lastError = errBuf.trim() || `nospeaker exited with code ${code}`;
    }
    broadcastState();
  });

  return broadcastState();
}

function startEngine(opts = {}) {
  if (opts.engineId && ENGINE_MAP.has(opts.engineId)) state.engineId = opts.engineId;
  if (typeof opts.idleHz === "number") state.idleHz = Math.min(160, Math.max(30, Math.round(opts.idleHz)));
  if (typeof opts.gas === "number") state.gas = Math.min(1, Math.max(0, opts.gas));
  if (typeof opts.boost === "number") state.boost = Math.min(1, Math.max(0, opts.boost));
  if (typeof opts.external === "boolean") state.external = opts.external;
  const g0 = state.gas;
  const b0 = state.boost;
  state.companion = null;
  spawnNospeaker(["--engine-live", "--engine", state.engineId, "--idle", String(state.idleHz)], "engine-live");
  state.gas = g0;
  state.boost = b0;
  if (g0 > 0) sendLive(`gas ${g0.toFixed(3)}`);
  if (b0 > 0) sendLive(`boost ${b0.toFixed(3)}`);
  if (state.gearMode === "manual") sendLive(`gear ${state.gear}`);
  for (const [band, cfg] of Object.entries(state.mixer)) {
    const bandMuted = band === "master" ? (cfg.muted || state.audioOut === "spk") : cfg.muted;
    sendLive(`mixer ${band} ${cfg.gain.toFixed(2)}`);
    sendLive(`mute ${band} ${bandMuted ? 1 : 0}`);
  }
  return broadcastState();
}

function setParams(opts = {}) {
  const extChanged = typeof opts.external === "boolean" && opts.external !== state.external;
  let engChanged = false;
  if (opts.engineId && ENGINE_MAP.has(opts.engineId)) {
    engChanged = opts.engineId !== state.engineId;
    state.engineId = opts.engineId;
    if (opts.applyDefaultIdle) state.idleHz = ENGINE_MAP.get(opts.engineId).defaultIdleHz;
  }
  if (typeof opts.idleHz === "number") state.idleHz = Math.min(160, Math.max(30, Math.round(opts.idleHz)));
  if (typeof opts.gas === "number") state.gas = Math.min(1, Math.max(0, opts.gas));
  if (typeof opts.boost === "number") state.boost = Math.min(1, Math.max(0, opts.boost));
  if (typeof opts.external === "boolean") state.external = opts.external;

  if (extChanged && state.mode === "engine-live") return startEngine();
  if (state.mode === "engine-live") {
    if (engChanged) sendLive(`engine ${state.engineId}`);
    if (typeof opts.idleHz === "number" || (engChanged && opts.applyDefaultIdle)) sendLive(`idle ${state.idleHz}`);
    if (typeof opts.gas === "number") sendLive(`gas ${state.gas.toFixed(3)}`);
    if (typeof opts.boost === "number") sendLive(`boost ${state.boost.toFixed(3)}`);
  }
  return broadcastState();
}

function setCpuAuto(enabled) {
  state.cpuAuto = Boolean(enabled);
  if (cpuTimer) {
    clearInterval(cpuTimer);
    cpuTimer = null;
  }
  if (!state.cpuAuto) {
    lowCpuStreak = 0;
    return broadcastState();
  }
  prevCpu = sampleCpu();
  cpuTimer = setInterval(() => {
    const cur = sampleCpu();
    const dTotal = cur.total - prevCpu.total;
    const dIdle = cur.idle - prevCpu.idle;
    prevCpu = cur;
    if (dTotal <= 0) return;
    state.cpuLoad = Math.min(1, Math.max(0, (dTotal - dIdle) / dTotal));
    if (!state.cpuAuto) return;
    if (state.cpuLoad > 0.22) {
      lowCpuStreak = 0;
      const g = Math.min(1, Math.max(0.05, (state.cpuLoad - 0.1) / 0.72));
      const b = state.cpuLoad > 0.55 ? Math.min(1, (state.cpuLoad - 0.55) / 0.45) : 0;
      if (state.mode === "stopped") startEngine({ gas: g, boost: b });
      else if (state.mode === "engine-live" && !state.touch.down) setParams({ gas: g, boost: b });
    } else {
      lowCpuStreak += 1;
      if (lowCpuStreak >= 4 && state.mode === "engine-live" && state.fsmState !== "STOPPING" && !state.touch.down) {
        stopChild(true);
        broadcastState();
      } else {
        broadcastState();
      }
    }
  }, 500);
  return broadcastState();
}

function pollAgentsOnce(overrideCount) {
  if (typeof overrideCount === "number") {
    state.activeAgents = Math.max(0, Math.round(overrideCount));
    const eng = engineForAgentCount(Math.max(1, state.activeAgents));
    const g = Math.min(1, state.activeAgents === 0 ? 0 : 0.12 + Math.min(12, state.activeAgents) * 0.065);
    if (state.mode === "stopped" && state.activeAgents > 0) startEngine({ engineId: eng, gas: g });
    else if (state.mode === "engine-live") setParams({ engineId: eng, applyDefaultIdle: eng !== state.engineId, gas: g });
    else broadcastState();
    return;
  }
  execFile("bb", ["thread", "list", "--json"], { timeout: 1500 }, (err, stdout) => {
    let count = 1;
    if (!err) {
      try {
        const rows = JSON.parse(stdout);
        if (Array.isArray(rows)) {
          count = rows.filter((r) => r.status === "active" || r.status === "starting").length || rows.length;
        }
      } catch {}
    }
    state.activeAgents = count;
    if (!state.agentsMode) return;
    const eng = engineForAgentCount(Math.max(1, count));
    const g = Math.min(1, count === 0 ? 0 : 0.12 + Math.min(12, count) * 0.065);
    if (state.mode === "stopped" && count > 0) startEngine({ engineId: eng, gas: g });
    else if (state.mode === "engine-live") setParams({ engineId: eng, applyDefaultIdle: eng !== state.engineId, gas: g });
    else broadcastState();
  });
}

function setAgentsMode(enabled, count) {
  state.agentsMode = Boolean(enabled);
  if (agentsTimer) {
    clearInterval(agentsTimer);
    agentsTimer = null;
  }
  if (state.agentsMode) {
    pollAgentsOnce(count);
    agentsTimer = setInterval(() => pollAgentsOnce(), 2000);
  }
  return broadcastState();
}

function readJsonBody(req) {
  return new Promise((resolve) => {
    let raw = "";
    req.on("data", (chunk) => {
      raw += chunk;
      if (raw.length > 1024 * 64) req.destroy();
    });
    req.on("end", () => {
      if (!raw.trim()) return resolve({});
      try {
        resolve(JSON.parse(raw));
      } catch {
        resolve({});
      }
    });
  });
}

function json(res, status, data) {
  res.writeHead(status, {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "no-store",
  });
  res.end(JSON.stringify(data));
}

function clamp01(v) {
  return Math.min(1, Math.max(0, Number(v) || 0));
}

function pushEverydayEvent(kind, title, detail) {
  const ev = {
    id: `${Date.now()}-${Math.random().toString(36).slice(2, 6)}`,
    kind,
    title,
    detail,
    ts: Date.now(),
  };
  state.everydayLog = [ev, ...state.everydayLog].slice(0, 14);
  sseBroadcast("everyday", ev);
  return ev;
}

function canFireStandbyHaptic() {
  return state.everydayAuto && state.standbyHaptics && state.mode === "stopped" && state.audioOut !== "spk";
}

function triggerSignal(sig) {
  if (state.audioOut === "spk") return;
  const bin = resolveBinary();
  if (!existsSync(bin)) return;
  execFile(bin, state.external ? ["signal", sig, "--external"] : ["signal", sig], { timeout: 3000 }, () => {});
}

function pollPowerOnce() {
  execFile("pmset", ["-g", "batt"], { timeout: 2000 }, (err, stdout) => {
    if (err || !stdout) return;
    const onAC = /AC Power/i.test(stdout);
    const m = stdout.match(/(\d+)%/);
    const pct = m ? Number(m[1]) : state.power.percent;
    state.power = {
      onAC,
      percent: pct,
      source: onAC ? "AC Power (MagSafe/USB-C)" : "Battery Power",
    };
    if (lastKnownAC !== null && lastKnownAC !== onAC) {
      if (onAC) {
        pushEverydayEvent("charger-in", "🔌 Зарядка підключена", `Живлення AC активне (${pct}%)`);
        if (state.everydayAuto) {
          if (state.mode === "engine-live") sendLive("blip");
          else if (state.mode === "companion") sendLive("greet");
          else if (canFireStandbyHaptic()) triggerSignal("build-ok");
        }
      } else {
        pushEverydayEvent("charger-out", "🔋 Перехід на батарею", `Живлення від батареї (${pct}%)`);
        if (canFireStandbyHaptic()) triggerSignal("tick");
      }
      broadcastState();
    } else if (lastKnownBattery !== null && lastKnownBattery >= 20 && pct < 20 && !onAC) {
      pushEverydayEvent("low-batt", "🪫 Низький заряд", `Залишилось ${pct}% батареї`);
      if (canFireStandbyHaptic()) triggerSignal("needs-input");
    }
    lastKnownAC = onAC;
    lastKnownBattery = pct;
  });
}

function handleHardwareSensors(frame) {
  const now = Date.now();
  const baseImu = frame.imu || {};
  const activeImu = simTiltOverride && now < simTiltOverride.until
    ? { ...baseImu, active: true, roll: simTiltOverride.roll, pitch: simTiltOverride.pitch }
    : baseImu;

  const roll = Number(activeImu.roll || 0);
  const pitch = Number(activeImu.pitch || 0);
  const tiltMag = Math.max(0, Math.hypot(roll, pitch) - 4);
  const gyroLoad = clamp01(tiltMag / 35);
  const gyroBias = Math.max(-1, Math.min(1, roll / 30));
  state.gyroStats = { load: Number(gyroLoad.toFixed(3)), bias: Number(gyroBias.toFixed(3)) };

  state.sensors = { ...frame, imu: activeImu, updatedAt: now };
  if (now - lastSensorBroadcastMs >= 45) {
    lastSensorBroadcastMs = now;
    sseBroadcast("sensors", { ...state.sensors, gyroStats: state.gyroStats, power: state.power });
  }

  const lid = frame.lid || {};
  if (lid.connected && typeof lid.angleDeg === "number") {
    if (state.lidZeroDeg === null) state.lidZeroDeg = Number(lid.angleDeg.toFixed(1));
    const deg = lid.angleDeg;
    const vel = Number(lid.vel || 0);

    if (state.lidMode === "auto") {
      if ((vel < -28 || (prevLidDeg !== null && prevLidDeg >= 28 && deg < 22)) && now - lastLidAutoActionMs > 1800) {
        lastLidAutoActionMs = now;
        pushEverydayEvent("lid-close", "😴 Кришка закривається", `Кут ${deg.toFixed(0)}° (${vel.toFixed(0)}°/s) — плавне глушіння`);
        if (state.mode === "engine-live") stopChild(true);
        else if (state.mode === "companion") sendLive("stop");
      } else if (((prevLidDeg !== null && prevLidDeg < 30 && deg >= 38) || Math.abs(vel) > 58) && now - lastLidAutoActionMs > 1600) {
        lastLidAutoActionMs = now;
        pushEverydayEvent("lid-open", "🚀 Кришка відкрилась / ривок", `Кут ${deg.toFixed(0)}° (${vel.toFixed(0)}°/s)`);
        if (state.mode === "engine-live") sendLive("blip");
        else if (state.mode === "companion") sendLive("greet");
        else if (canFireStandbyHaptic()) startEngine({ gas: 0.16 });
      } else if (state.mode === "engine-live") {
        const lidGas = clamp01((deg - state.lidZeroDeg - 4) / 24);
        if (Math.abs(lidGas - lastLidAutoGas) >= 0.025) {
          lastLidAutoGas = lidGas;
          state.gas = Number(lidGas.toFixed(3));
          sendLive(`gas ${state.gas.toFixed(3)}`);
        }
      }
    } else if (state.lidMode === "cord" && Math.abs(vel) > 35 && now - lastCordTriggerMs > 1500) {
      lastCordTriggerMs = now;
      pushEverydayEvent("lid-cord", "🪢 Шнур-стартер (Кришка)", `Швидкість ${vel.toFixed(0)}°/s`);
      if (state.mode === "engine-live") sendLive("blip");
      else if (state.standbyHaptics || state.mode !== "stopped") startEngine({ gas: 0.15 });
    } else if (state.mode === "engine-live" && (state.lidMode === "spring" || state.lidMode === "fixed")) {
      const targetGas =
        state.lidMode === "spring"
          ? clamp01(Math.abs(deg - state.lidZeroDeg) / 22)
          : clamp01((deg - 65) / 55);
      if (Math.abs(targetGas - state.gas) >= 0.018) {
        state.gas = Number(targetGas.toFixed(3));
        sendLive(`gas ${state.gas.toFixed(3)}`);
      }
    }
    if (state.mode === "lab" && now - lastHwLidSentMs >= 45) {
      lastHwLidSentMs = now;
      sendLive(`lid ${deg.toFixed(2)} ${vel.toFixed(2)}`);
    }
    prevLidDeg = deg;
  }

  const touch = frame.touch || {};
  const hwDown = Boolean(touch.down);
  const rawSize = Number(touch.size || 0);
  const hwPressure = hwDown ? clamp01((rawSize - 0.35) / 1.35) : 0;
  if (hwDown && rawSize >= 1.50) {
    if (hwForceHoldSinceMs === 0) hwForceHoldSinceMs = now;
    if (now - hwForceHoldSinceMs >= 120 && !prevHwForceClick) {
      prevHwForceClick = true;
      pushEverydayEvent("force-click", "👆 Force Click трекпада", `Глибокий натиск ${Math.round(hwPressure * 100)}%`);
      if (state.mode === "engine-live") sendLive("blip");
      else if (state.mode === "companion") sendLive("scan");
      else if (canFireStandbyHaptic()) triggerSignal("tick");
    }
  } else {
    hwForceHoldSinceMs = 0;
    if (!hwDown || rawSize < 1.15) prevHwForceClick = false;
  }

  if (!state.touch.down && (hwDown || lastHwTouchDown)) {
    lastHwTouchDown = hwDown;
    const x = clamp01(touch.x ?? 0.5);
    const y = clamp01(touch.y ?? 0.5);
    if (state.mode === "lab") {
      sendLive(`touch ${x.toFixed(3)} ${y.toFixed(3)} ${hwPressure.toFixed(3)} ${hwDown ? 1 : 0}`);
    } else if (state.mode === "companion") {
      sendLive(`touch ${x.toFixed(3)} ${y.toFixed(3)} ${hwPressure.toFixed(3)}`);
    } else if (state.mode === "engine-live") {
      const combinedBoost = state.gyroActive ? clamp01(Math.max(hwPressure, gyroLoad * 0.65)) : hwPressure;
      if (!hwDown || Math.abs(combinedBoost - lastHwBoostSent) >= 0.03) {
        lastHwBoostSent = hwDown ? combinedBoost : -1;
        state.boost = Number(combinedBoost.toFixed(3));
        sendLive(`boost ${state.boost.toFixed(3)}`);
      }
    }
  } else if (!state.touch.down && !hwDown && state.gyroActive && state.mode === "engine-live") {
    const gyroBoost = Number((gyroLoad * 0.65).toFixed(3));
    if (Math.abs(gyroBoost - lastHwBoostSent) >= 0.03) {
      lastHwBoostSent = gyroBoost;
      state.boost = gyroBoost;
      sendLive(`boost ${gyroBoost.toFixed(3)}`);
    }
  }

  if (activeImu.active) {
    if (state.gyroActive && state.mode === "engine-live" && Math.abs(gyroBias - lastEngineTiltSent) >= 0.08) {
      lastEngineTiltSent = gyroBias;
      sendLive(`tilt ${gyroBias.toFixed(3)}`);
    }
    if (state.gyroActive && Math.hypot(roll, pitch) > 20 && now - lastTiltEventMs > 2400) {
      lastTiltEventMs = now;
      pushEverydayEvent("gyro-tilt", "🧭 Гіроскоп: нахил корпуса", `Roll ${roll.toFixed(1)}° · Pitch ${pitch.toFixed(1)}° → навантаження ${Math.round(gyroLoad * 100)}%`);
    }
    if (state.mode === "lab" && now - lastHwTiltSentMs >= 65) {
      lastHwTiltSentMs = now;
      sendLive(`tilt ${roll.toFixed(2)} ${pitch.toFixed(2)}`);
    }
    const ax = Number(activeImu.ax || 0);
    const ay = Number(activeImu.ay || 0);
    const az = Number(activeImu.az || -1);
    if (prevImuAccel) {
      const da = Math.hypot(ax - prevImuAccel.ax, ay - prevImuAccel.ay, az - prevImuAccel.az);
      if (da > 0.42 && now - lastImuKnockMs > 380) {
        lastImuKnockMs = now;
        pushEverydayEvent("knock", "🔨 Стук по корпусу (IMU)", `Імпульс ${da.toFixed(2)}g`);
        if (state.mode === "lab") sendLive("strike");
        else if (state.mode === "engine-live" && state.everydayAuto && da > 0.48) sendLive("blip");
        else if (state.mode === "companion") sendLive("giggle");
        else if (canFireStandbyHaptic() && da > 0.65) triggerSignal("tick");
        sseBroadcast("knock", { da: Number(da.toFixed(3)), ts: now });
      }
    }
    prevImuAccel = { ax, ay, az };
    if (state.mode === "gyro-pad" || state.gyroPad.enabled) {
      stepGyroPad(activeImu, now);
    }
  }
}

function emitGyroPadCue(kind, hz, levelScale = 1.0, roll = 0, pitch = 0, now = Date.now()) {
  const gp = state.gyroPad;
  const lvl = Math.min(1, Math.max(0.08, gp.intensity * levelScale));
  const roundedHz = Math.round(hz);
  gp.lastEvent = { kind, hz: roundedHz, ts: now };
  if (state.mode === "gyro-pad" && state.audioOut !== "spk") {
    if (kind === "tick") sendLive(`tick ${lvl.toFixed(3)} ${roundedHz}`);
    else sendLive(`${kind} ${lvl.toFixed(3)}`);
  }
  sseBroadcast("gyropad", { ...gp, roll, pitch, hit: kind, hz: roundedHz, ts: now });
}

function stepGyroPad(imu, now) {
  const gp = state.gyroPad;
  const roll = Number(imu.roll || 0);
  const pitch = Number(imu.pitch || 0);
  const dt = gyroPadPrevMs > 0 ? Math.max(0.015, Math.min(0.2, (now - gyroPadPrevMs) / 1000)) : 0.04;

  // Spatial departure radius from anchor point (roll0, pitch0)
  const dSpace = Math.hypot(roll - gp.anchor.roll, pitch - gp.anchor.pitch);
  const span = Math.max(1, gp.rangeDeg - gp.deadzoneDeg);
  const spatialProg = clamp01((dSpace - gp.deadzoneDeg) / span);

  // Dynamic tilt velocity + acceleration impulse
  const tiltRate = gyroPadPrevRoll !== null ? Math.hypot(roll - gyroPadPrevRoll, pitch - gyroPadPrevPitch) / dt : 0;
  const gyroNorm = Math.hypot(Number(imu.gx || 0), Number(imu.gy || 0), Number(imu.gz || 0));
  const accelDev = Math.abs(Math.hypot(Number(imu.ax || 0), Number(imu.ay || 0), Number(imu.az || -1)) - 1.0) * 65;
  const rawMotion = Math.max(tiltRate, gyroNorm * 1.15, accelDev);
  gyroPadMotionEma = gyroPadMotionEma * 0.48 + rawMotion * 0.52;

  gyroPadPrevRoll = roll;
  gyroPadPrevPitch = pitch;
  gyroPadPrevMs = now;

  const peakMotionRef = 58 / Math.max(0.2, gp.motionSens);
  const motionProg = clamp01(Math.max(0, gyroPadMotionEma - 4) / peakMotionRef);
  const progress =
    gp.source === "spatial" ? spatialProg :
    gp.source === "motion" ? motionProg :
    Math.max(spatialProg, motionProg);

  gp.distanceDeg = Number(dSpace.toFixed(2));
  gp.progress = Number(progress.toFixed(3));
  gp.motionScore = Number(motionProg.toFixed(3));

  if (now - gyroPadLastSseMs >= 45) {
    gyroPadLastSseMs = now;
    sseBroadcast("gyropad", { ...gp, roll, pitch, hit: null, ts: now });
  }

  const notch = progress <= 0 ? -1 : Math.floor((progress * gp.rangeDeg) / Math.max(0.5, gp.stepDeg));
  const minCooldownOk = (now - gyroPadLastPulseMs) >= 34;

  if (gp.style === "twitter") {
    if (progress >= 1.0 && !gp.latched) {
      gp.latched = true;
      gp.lastNotch = notch;
      gyroPadLastPulseMs = now;
      emitGyroPadCue("peak", 340, 1.0, roll, pitch, now);
      return;
    }
    if (gp.latched && progress <= gp.hysteresis) {
      gp.latched = false;
      gp.lastNotch = Math.max(-1, notch);
      gyroPadLastPulseMs = now;
      emitGyroPadCue("return", 175, 0.72, roll, pitch, now);
      return;
    }
    if (!gp.latched && notch > gp.lastNotch && minCooldownOk) {
      gp.lastNotch = notch;
      gyroPadLastPulseMs = now;
      emitGyroPadCue("tick", 165 + progress * 205, 0.38 + progress * 0.45, roll, pitch, now);
    } else if (!gp.latched && notch < gp.lastNotch) {
      gp.lastNotch = notch;
    }
  } else if (gp.style === "detent") {
    if (progress >= 1.0 && !gp.latched) {
      gp.latched = true;
      gp.lastNotch = notch;
      gyroPadLastPulseMs = now;
      emitGyroPadCue("peak", 320, 0.95, roll, pitch, now);
      return;
    }
    if (gp.latched && progress <= gp.hysteresis) gp.latched = false;
    if (notch !== gp.lastNotch && notch >= 0 && minCooldownOk) {
      gp.lastNotch = notch;
      gyroPadLastPulseMs = now;
      emitGyroPadCue("tick", 220 + progress * 90, 0.68, roll, pitch, now);
    } else if (notch < 0) {
      gp.lastNotch = -1;
    }
  } else if (gp.style === "geiger") {
    if (progress >= 1.0 && !gp.latched) {
      gp.latched = true;
      gyroPadLastPulseMs = now;
      emitGyroPadCue("peak", 360, 1.0, roll, pitch, now);
      return;
    }
    if (gp.latched && progress <= gp.hysteresis) {
      gp.latched = false;
      emitGyroPadCue("return", 165, 0.6, roll, pitch, now);
      return;
    }
    if (!gp.latched && progress > 0.08) {
      const interval = 280 - progress * 235;
      if (now - gyroPadLastGeigerMs >= interval) {
        gyroPadLastGeigerMs = now;
        gyroPadLastPulseMs = now;
        emitGyroPadCue("tick", 190 + progress * 240, 0.35 + progress * 0.55, roll, pitch, now);
      }
    }
  } else if (gp.style === "boundary") {
    if (progress >= 1.0 && !gp.latched) {
      gp.latched = true;
      gyroPadLastPulseMs = now;
      emitGyroPadCue("wall", 118, 1.0, roll, pitch, now);
    } else if (gp.latched && progress <= gp.hysteresis) {
      gp.latched = false;
      gyroPadLastPulseMs = now;
      emitGyroPadCue("return", 180, 0.55, roll, pitch, now);
    }
  }
}

function stopSensorStreamer() {
  if (sensorRestartTimer) {
    clearTimeout(sensorRestartTimer);
    sensorRestartTimer = null;
  }
  const ch = sensorChild;
  sensorChild = null;
  if (ch && !ch.killed) {
    try {
      ch.kill("SIGTERM");
    } catch {}
  }
}

function startSensorStreamer() {
  if (!state.sensorsEnabled || sensorChild) return;
  const bin = resolveBinary();
  if (!existsSync(bin)) return;
  const ch = spawn(bin, ["--sensors-stream"], { stdio: ["ignore", "pipe", "ignore"] });
  sensorChild = ch;
  let buf = "";
  ch.stdout.setEncoding("utf8");
  ch.stdout.on("data", (chunk) => {
    if (sensorChild !== ch) return;
    buf += chunk;
    let nl = buf.indexOf("\n");
    while (nl !== -1) {
      const line = buf.slice(0, nl).trim();
      buf = buf.slice(nl + 1);
      if (line.startsWith("{")) {
        try {
          handleHardwareSensors(JSON.parse(line));
        } catch {}
      }
      nl = buf.indexOf("\n");
    }
  });
  ch.on("exit", () => {
    if (sensorChild === ch) sensorChild = null;
    if (state.sensorsEnabled && !sensorRestartTimer) {
      sensorRestartTimer = setTimeout(() => {
        sensorRestartTimer = null;
        startSensorStreamer();
      }, 2000);
    }
  });
}

const server = http.createServer(async (req, res) => {
  let pathname = "/";
  try {
    pathname = new URL(req.url ?? "/", `http://${HOST}:${PORT}`).pathname;
  } catch {
    return json(res, 400, { ok: false, error: "Invalid request URL" });
  }

  if (req.method === "GET" && (pathname === "/" || pathname === "/index.html")) {
    try {
      const html = readFileSync(path.join(__dirname, "index.html"), "utf8");
      res.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" });
      res.end(html);
    } catch (e) {
      return json(res, 500, { ok: false, error: String(e) });
    }
    return;
  }

  if (req.method === "GET" && pathname === "/api/health") {
    const bin = resolveBinary();
    return json(res, 200, {
      ok: true,
      port: PORT,
      binary: bin,
      binaryExists: existsSync(bin),
      running: activeChild !== null,
      mode: state.mode,
      sensorsStream: sensorChild !== null,
    });
  }

  if (req.method === "GET" && pathname === "/api/state") {
    return json(res, 200, { ...snapshotState(), engines: ENGINE_SPECS });
  }

  if (req.method === "GET" && pathname === "/api/events") {
    res.writeHead(200, {
      "Content-Type": "text/event-stream; charset=utf-8",
      "Cache-Control": "no-cache",
      Connection: "keep-alive",
    });
    sseClients.add(res);
    res.write(`event: state\ndata: ${JSON.stringify(snapshotState())}\n\n`);
    req.on("close", () => sseClients.delete(res));
    return;
  }

  if (req.method === "GET" && pathname === "/api/sensors") {
    const bin = resolveBinary();
    return execFile(bin, ["--sensors", "--json"], { timeout: 4000 }, (err, stdout, stderr) => {
      if (err) return json(res, 500, { ok: false, error: stderr.trim() || err.message });
      try {
        return json(res, 200, JSON.parse(stdout.trim()));
      } catch (e) {
        return json(res, 500, { ok: false, error: String(e) });
      }
    });
  }

  if (req.method === "POST") {
    const body = await readJsonBody(req);
    switch (pathname) {
      case "/api/start":
        return json(res, 200, startEngine(body));
      case "/api/stop":
        stopChild(true);
        return json(res, 200, broadcastState());
      case "/api/kill":
        stopChild(false);
        return json(res, 200, broadcastState());
      case "/api/params":
        return json(res, 200, setParams(body));
      case "/api/gear":
        if (body.gear === "auto") {
          state.gearMode = "auto";
          sendLive("gear auto");
        } else {
          state.gearMode = "manual";
          state.gear = Math.max(1, Math.min(6, Number(body.gear) || 1));
          sendLive(`gear ${state.gear}`);
        }
        return json(res, 200, broadcastState());
      case "/api/mixer": {
        const band = body.band;
        if (band && state.mixer[band]) {
          if (typeof body.gain === "number") {
            state.mixer[band].gain = Math.max(0, Math.min(1.5, body.gain));
            sendLive(`mixer ${band} ${state.mixer[band].gain.toFixed(2)}`);
          }
          if (typeof body.muted === "boolean") {
            state.mixer[band].muted = body.muted;
            const effectiveMuted = band === "master" ? (body.muted || state.audioOut === "spk") : body.muted;
            sendLive(`mute ${band} ${effectiveMuted ? 1 : 0}`);
          }
        }
        return json(res, 200, broadcastState());
      }
      case "/api/blip":
        if (state.mode !== "engine-live") startEngine({ gas: 0 });
        sendLive("blip");
        return json(res, 200, broadcastState());
      case "/api/touch": {
        const down = Boolean(body.down);
        const x = clamp01(body.x ?? 0.5);
        const y = clamp01(body.y ?? 0.5);
        const pressure = clamp01(body.pressure ?? 0);
        state.touch = { down, x, y, pressure };
        if (state.mode === "companion") {
          sendLive(`touch ${x.toFixed(3)} ${y.toFixed(3)} ${(down ? pressure : 0).toFixed(3)}`);
        } else if (state.mode === "lab") {
          sendLive(`touch ${x.toFixed(3)} ${y.toFixed(3)} ${(down ? pressure : 0).toFixed(3)} ${down ? 1 : 0}`);
        } else if (state.mode === "engine-live") {
          state.boost = down ? pressure : 0;
          sendLive(`boost ${state.boost.toFixed(3)}`);
          if (down) {
            state.gas = Math.min(1, Math.max(0, y * 0.65 + pressure * 0.45));
            sendLive(`gas ${state.gas.toFixed(3)}`);
          }
        }
        return json(res, 200, broadcastState());
      }
      case "/api/cpu-auto":
        return json(res, 200, setCpuAuto(body.enabled));
      case "/api/agents-mode":
        return json(res, 200, setAgentsMode(body.enabled, body.count));
      case "/api/preset": {
        const preset = body.preset ?? "v8";
        const args = preset === "v8" ? ["--v8", "--engine", state.engineId] : [`--${preset}`];
        return json(res, 200, spawnNospeaker(args, preset));
      }
      case "/api/signal": {
        triggerSignal(body.signal ?? "tick");
        return json(res, 200, snapshotState());
      }
      case "/api/companion": {
        const ch = body.character ?? "duo";
        const act = body.action;
        if (act === "stop") {
          stopChild(false);
          return json(res, 200, broadcastState());
        }
        state.lastCompanionAction = { character: ch, action: act || "greet", ts: Date.now() };
        sseBroadcast("companion", state.lastCompanionAction);
        if (state.mode === "companion") {
          state.companion = ch;
          sendLive(ch);
          if (act) sendLive(act);
          return json(res, 200, broadcastState());
        }
        spawnNospeaker(["--companion", ch], "companion");
        state.companion = ch;
        if (act && act !== "greet") sendLive(act);
        return json(res, 200, broadcastState());
      }
      case "/api/lid-mode": {
        const nextMode = ["off", "auto", "spring", "fixed", "cord"].includes(body.lidMode) ? body.lidMode : "auto";
        state.lidMode = nextMode;
        if (nextMode !== "off" && state.lidZeroDeg === null && typeof state.sensors?.lid?.angleDeg === "number") {
          state.lidZeroDeg = Number(state.sensors.lid.angleDeg.toFixed(1));
        }
        return json(res, 200, broadcastState());
      }
      case "/api/gyro-toggle": {
        state.gyroActive = Boolean(body.enabled);
        return json(res, 200, broadcastState());
      }
      case "/api/gyro-pad": {
        const gp = state.gyroPad;
        if (typeof body.enabled === "boolean") gp.enabled = body.enabled;
        if (["motion", "spatial", "hybrid"].includes(body.source)) gp.source = body.source;
        if (["twitter", "detent", "geiger", "boundary"].includes(body.style)) gp.style = body.style;
        if (typeof body.rangeDeg === "number") gp.rangeDeg = Math.min(45, Math.max(3, body.rangeDeg));
        if (typeof body.deadzoneDeg === "number") gp.deadzoneDeg = Math.min(8, Math.max(0.2, body.deadzoneDeg));
        if (typeof body.stepDeg === "number") gp.stepDeg = Math.min(10, Math.max(0.8, body.stepDeg));
        if (typeof body.motionSens === "number") gp.motionSens = Math.min(2.5, Math.max(0.2, body.motionSens));
        if (typeof body.intensity === "number") gp.intensity = Math.min(1.0, Math.max(0.1, body.intensity));
        if (typeof body.hysteresis === "number") gp.hysteresis = Math.min(0.92, Math.max(0.4, body.hysteresis));

        if (gp.enabled && state.mode !== "gyro-pad") {
          const imu = state.sensors?.imu || {};
          if (imu.active && gp.anchor.roll === 0 && gp.anchor.pitch === 0) {
            gp.anchor = { roll: Number((imu.roll || 0).toFixed(2)), pitch: Number((imu.pitch || 0).toFixed(2)) };
          }
          gp.latched = false;
          gp.lastNotch = -1;
          spawnNospeaker(["--gyro-pad"], "gyro-pad");
          gp.enabled = true;
        } else if (body.enabled === false && state.mode === "gyro-pad") {
          stopChild(false);
        }
        return json(res, 200, broadcastState());
      }
      case "/api/gyro-pad-anchor": {
        const imu = state.sensors?.imu || {};
        const roll = typeof body.roll === "number" ? body.roll : Number(imu.roll || 0);
        const pitch = typeof body.pitch === "number" ? body.pitch : Number(imu.pitch || 0);
        state.gyroPad.anchor = { roll: Number(roll.toFixed(2)), pitch: Number(pitch.toFixed(2)) };
        state.gyroPad.latched = false;
        state.gyroPad.lastNotch = -1;
        state.gyroPad.distanceDeg = 0;
        state.gyroPad.progress = 0;
        pushEverydayEvent("gyro-anchor", "📍 Точку в просторі зафіксовано", `Якір (${state.gyroPad.anchor.roll}°, ${state.gyroPad.anchor.pitch}°)`);
        return json(res, 200, broadcastState());
      }
      case "/api/gyro-pad-test": {
        const ev = String(body.event || "peak");
        if (!state.gyroPad.enabled || state.mode !== "gyro-pad") {
          state.gyroPad.enabled = true;
          spawnNospeaker(["--gyro-pad"], "gyro-pad");
        }
        const imu = state.sensors?.imu || {};
        if (ev === "ramp") {
          emitGyroPadCue("tick", 180, 0.5, imu.roll || 0, imu.pitch || 0);
          setTimeout(() => emitGyroPadCue("tick", 240, 0.65, imu.roll || 0, imu.pitch || 0), 90);
          setTimeout(() => emitGyroPadCue("tick", 310, 0.8, imu.roll || 0, imu.pitch || 0), 180);
          setTimeout(() => emitGyroPadCue("peak", 350, 1.0, imu.roll || 0, imu.pitch || 0), 290);
        } else {
          emitGyroPadCue(["tick", "peak", "return", "wall"].includes(ev) ? ev : "peak", ev === "tick" ? 240 : 340, 1.0, imu.roll || 0, imu.pitch || 0);
        }
        return json(res, 200, broadcastState());
      }
      case "/api/everyday": {
        state.everydayAuto = Boolean(body.enabled);
        return json(res, 200, broadcastState());
      }
      case "/api/standby-haptics": {
        state.standbyHaptics = Boolean(body.enabled);
        return json(res, 200, broadcastState());
      }
      case "/api/audio-out": {
        const nextOut = ["pad", "spk", "both"].includes(body.audioOut) ? body.audioOut : "pad";
        state.audioOut = nextOut;
        if (state.mode === "engine-live") {
          const muted = nextOut === "spk" || state.mixer.master?.muted;
          sendLive(`mute master ${muted ? 1 : 0}`);
        }
        return json(res, 200, broadcastState());
      }
      case "/api/simulate-everyday": {
        const sc = String(body.scenario || "");
        if (sc === "charger-in") {
          state.power = { ...state.power, onAC: true, source: "AC Power (Simulated)" };
          pushEverydayEvent("charger-in", "🔌 Зарядка підключена", "Симуляція: MagSafe заряджає MacBook — вітальний акорд");
          if (state.mode === "engine-live") sendLive("blip");
          else if (state.mode === "companion") sendLive("greet");
          else triggerSignal("build-ok");
        } else if (sc === "charger-out") {
          state.power = { ...state.power, onAC: false, source: "Battery Power (Simulated)" };
          pushEverydayEvent("charger-out", "🔋 Знято із зарядки", "Симуляція: перехід на автономне живлення");
          triggerSignal("tick");
        } else if (sc === "shutdown") {
          pushEverydayEvent("lid-close", "😴 Вимкнення / Закриття кришки", "Плавне глушіння двигуна з дожигом + сонний видих");
          if (state.mode === "engine-live") stopChild(true);
          else {
            startEngine({ gas: 0.25 });
            setTimeout(() => stopChild(true), 450);
          }
        } else if (sc === "wake") {
          pushEverydayEvent("lid-open", "🚀 Відкриття кришки / Пробудження", "Стартер → прогрів → рівний холостий хід");
          startEngine({ gas: 0.22 });
          setTimeout(() => setParams({ gas: 0 }), 700);
        } else if (sc === "gyro-tilt") {
          simTiltOverride = { roll: 26, pitch: -8, until: Date.now() + 2200 };
          pushEverydayEvent("gyro-tilt", "🧭 Гіроскоп: нахил 26°", "Бічне перевантаження повертає баланс банок і додає буст");
          if (state.mode !== "engine-live" && state.mode !== "lab") startEngine({ gas: 0.35, boost: 0.55 });
          else sendLive("boost 0.650");
        } else if (sc === "force-click") {
          pushEverydayEvent("force-click", "👆 Force Click трекпада (95%)", "Глибокий клік -> турбо-удар або плазмовий розряд EVE");
          if (state.mode === "engine-live") {
            setParams({ boost: 0.95 });
            sendLive("blip");
            setTimeout(() => setParams({ boost: 0 }), 450);
          } else if (state.mode === "companion") {
            sendLive("touch 0.500 0.500 0.960");
          } else {
            triggerSignal("build-ok");
          }
        } else if (sc === "cpu-spike") {
          pushEverydayEvent("cpu-spike", "⚡ Сплеск CPU (імітація збірки)", "Включено CPU Auto + короткий прогрів до відсічки");
          setCpuAuto(true);
          startEngine({ gas: 0.72 });
          setTimeout(() => {
            setParams({ gas: 0.1 });
            triggerSignal("build-ok");
          }, 1400);
        } else if (sc === "knock") {
          pushEverydayEvent("knock", "🔨 Стук по корпусу MacBook", "Сейсмічний імпульс IMU");
          sseBroadcast("knock", { da: 0.85, ts: Date.now() });
          if (state.mode === "lab") sendLive("strike");
          else if (state.mode === "engine-live") sendLive("blip");
          else if (state.mode === "companion") sendLive("giggle");
          else triggerSignal("tick");
        }
        return json(res, 200, broadcastState());
      }
      case "/api/lid-zero": {
        if (typeof state.sensors?.lid?.angleDeg === "number") {
          state.lidZeroDeg = Number(state.sensors.lid.angleDeg.toFixed(1));
        }
        return json(res, 200, broadcastState());
      }
      case "/api/sensors-stream": {
        state.sensorsEnabled = Boolean(body.enabled);
        if (state.sensorsEnabled) startSensorStreamer();
        else stopSensorStreamer();
        return json(res, 200, broadcastState());
      }
      case "/api/lab": {
        const act = body.action;
        const kind = body.kind ?? state.labKind ?? "safe";
        if (act === "stop") {
          stopChild(false);
          return json(res, 200, broadcastState());
        }
        state.labKind = kind;
        if (state.mode === "lab") {
          if (body.kind) sendLive(`mode ${kind}`);
          if (act) sendLive(act);
          if (typeof body.roll === "number" && typeof body.pitch === "number") {
            sendLive(`tilt ${Number(body.roll).toFixed(2)} ${Number(body.pitch).toFixed(2)}`);
          }
          if (typeof body.lidDeg === "number") {
            sendLive(`lid ${Number(body.lidDeg).toFixed(2)} ${Number(body.lidVel || 0).toFixed(2)}`);
          }
          return json(res, 200, broadcastState());
        }
        state.labState = { lab: kind, dial: 0, target: 18, stage: 1, unlocked: false, strikes: 0, lid: state.sensors?.lid?.angleDeg ?? 110, pressure: 0 };
        spawnNospeaker(["--lab", kind], "lab");
        if (act) sendLive(act);
        return json(res, 200, broadcastState());
      }
      default:
        return json(res, 404, { ok: false, error: `Unknown endpoint: ${pathname}` });
    }
  }

  return json(res, 404, { ok: false, error: "Not found" });
});

function shutdown() {
  state.sensorsEnabled = false;
  stopSensorStreamer();
  if (powerTimer) clearInterval(powerTimer);
  if (cpuTimer) clearInterval(cpuTimer);
  if (agentsTimer) clearInterval(agentsTimer);
  stopChild(false);
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 500);
}

process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);

server.listen(PORT, HOST, () => {
  startSensorStreamer();
  pollPowerOnce();
  powerTimer = setInterval(pollPowerOnce, 2500);
  console.log(`V8 Web Deck listening on http://${HOST}:${PORT} (nospeaker=${resolveBinary()})`);
});
