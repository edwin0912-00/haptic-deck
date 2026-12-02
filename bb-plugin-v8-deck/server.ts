import { execFile, spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { existsSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { defineRpcContract, type BbPluginApi } from "@get-bb/plugin-sdk";
import { z } from "zod";
import {
  createDefaultMixer,
  ENGINE_MAP,
  ENGINE_SPECS,
  type CompanionAction,
  type CompanionCharacter,
  type EngineFSMState,
  type MixerBandId,
  type MixerConfig,
} from "./engines";

const modeSchema = z.enum([
  "stopped",
  "engine-live",
  "companion",
  "v8",
  "valkyries",
  "scifi",
  "scifi-low",
  "sweep",
]);
const presetSchema = z.enum(["v8", "valkyries", "scifi", "scifi-low", "sweep"]);
const fsmStateSchema = z.enum([
  "OFF",
  "CRANKING",
  "IGNITION",
  "CATCH",
  "WARMUP",
  "IDLE",
  "CRUISE",
  "PULL",
  "STOPPING",
]);
const gearModeSchema = z.enum(["auto", "manual"]);
const mixerBandSchema = z.enum([
  "tick",
  "fundamental",
  "h2",
  "h3",
  "turbo",
  "overrun",
  "master",
]);
const companionCharSchema = z.enum(["eve", "walle", "duo"]);
const companionActionSchema = z.enum(["greet", "giggle", "crunch", "scan", "stop"]);
const signalSchema = z.enum(["build-ok", "build-fail", "needs-input", "tick"]);

const mixerBandStateSchema = z.object({
  gain: z.number(),
  muted: z.boolean(),
});

const stateSchema = z.object({
  running: z.boolean(),
  mode: modeSchema,
  engineId: z.string(),
  idleHz: z.number(),
  gas: z.number(),
  boost: z.number(),
  effectiveHz: z.number(),
  rpm: z.number(),
  gear: z.number().int().min(1).max(6),
  gearMode: gearModeSchema,
  fsmState: fsmStateSchema,
  bankL: z.number(),
  bankR: z.number(),
  shiftFlash: z.boolean(),
  mixer: z.record(mixerBandSchema, mixerBandStateSchema),
  cpuAuto: z.boolean(),
  cpuLoad: z.number(),
  agentsMode: z.boolean(),
  activeAgents: z.number().int(),
  companion: companionCharSchema.nullable(),
  touch: z.object({
    down: z.boolean(),
    x: z.number(),
    y: z.number(),
    pressure: z.number(),
  }),
  external: z.boolean(),
  lastError: z.string().nullable(),
});

export type DeckState = z.infer<typeof stateSchema>;
export type PresetMode = z.infer<typeof presetSchema>;

export interface EngineTick {
  engine: string;
  rpm: number;
  hz: number;
  crankDeg: number;
  firingIdx: number;
  gas: number;
  boost?: number;
  gear?: number;
  gearMode?: "auto" | "manual";
  fsmState?: EngineFSMState;
  bankL?: number;
  bankR?: number;
  shiftFlash?: boolean;
}

const sensorsOutputSchema = z.object({
  lid: z.object({
    connected: z.boolean(),
    angleDeg: z.number().nullable(),
    status: z.string(),
  }),
  touch: z.object({
    devices: z.number(),
    down: z.boolean(),
    x: z.number(),
    y: z.number(),
    size: z.number(),
  }),
  imu: z.object({
    devices: z.number(),
    socketActive: z.boolean(),
    status: z.string(),
  }),
});

export type SensorsProbe = z.infer<typeof sensorsOutputSchema>;

export const rpcContract = defineRpcContract({
  get_state: {
    input: z.null(),
    output: stateSchema,
  },
  start_engine: {
    input: z
      .object({
        engineId: z.string().optional(),
        idleHz: z.number().min(30).max(160).optional(),
        gas: z.number().min(0).max(1).optional(),
        boost: z.number().min(0).max(1).optional(),
        external: z.boolean().optional(),
      })
      .strict(),
    output: stateSchema,
  },
  set_engine_params: {
    input: z
      .object({
        engineId: z.string().optional(),
        idleHz: z.number().min(30).max(160).optional(),
        gas: z.number().min(0).max(1).optional(),
        boost: z.number().min(0).max(1).optional(),
        external: z.boolean().optional(),
        applyDefaultIdle: z.boolean().optional(),
      })
      .strict(),
    output: stateSchema,
  },
  set_gear: {
    input: z
      .object({
        gear: z.union([z.literal("auto"), z.number().int().min(1).max(6)]),
      })
      .strict(),
    output: stateSchema,
  },
  set_mixer: {
    input: z
      .object({
        band: mixerBandSchema,
        gain: z.number().min(0).max(1.5).optional(),
        muted: z.boolean().optional(),
      })
      .strict(),
    output: stateSchema,
  },
  set_touch: {
    input: z
      .object({
        down: z.boolean(),
        x: z.number().min(0).max(1),
        y: z.number().min(0).max(1),
        pressure: z.number().min(0).max(1),
      })
      .strict(),
    output: stateSchema,
  },
  set_cpu_auto: {
    input: z.object({ enabled: z.boolean() }).strict(),
    output: stateSchema,
  },
  set_agents_cylinders: {
    input: z.object({ enabled: z.boolean() }).strict(),
    output: stateSchema,
  },
  trigger_companion: {
    input: z
      .object({
        character: companionCharSchema,
        action: companionActionSchema.optional(),
      })
      .strict(),
    output: stateSchema,
  },
  play_signal: {
    input: z.object({ signal: signalSchema }).strict(),
    output: stateSchema,
  },
  get_sensors: {
    input: z.null(),
    output: sensorsOutputSchema,
  },
  blip: {
    input: z.null(),
    output: stateSchema,
  },
  play_preset: {
    input: z
      .object({
        preset: presetSchema,
        engineId: z.string().optional(),
        external: z.boolean().optional(),
      })
      .strict(),
    output: stateSchema,
  },
  stop: {
    input: z.null(),
    output: stateSchema,
  },
  kill_engine: {
    input: z.null(),
    output: stateSchema,
  },
});

const STATE_CHANGED = "deck-state";
const ENGINE_TICK = "engine-tick";

function resolveNospeakerBinary(): string {
  const candidates = [
    path.resolve(import.meta.dirname, "bin/nospeaker"),
    path.resolve(import.meta.dirname, "../bin/nospeaker"),
    "/Users/airliner/.bb/plugins/environment-personal-workspace/host-data/workspaces/thr_y262dz2tzt/nospeaker/nospeaker",
  ];
  for (const candidate of candidates) {
    if (existsSync(candidate)) return candidate;
  }
  return candidates[0];
}

function sampleCpuSnapshot(): { idle: number; total: number } {
  let idle = 0;
  let total = 0;
  for (const cpu of os.cpus()) {
    const t = cpu.times;
    idle += t.idle;
    total += t.user + t.nice + t.sys + t.idle + t.irq;
  }
  return { idle, total };
}

function engineForAgentCount(count: number): string {
  if (count <= 4) return "bmw-b48";
  if (count === 5) return "audi-i5";
  if (count === 6) return "bmw-i6";
  if (count <= 8) return "muscle-v8";
  if (count <= 10) return "gallardo-2";
  return "v12-60";
}

export default async function plugin(bb: BbPluginApi) {
  let engineId = ENGINE_SPECS[0].id;
  let idleHz = ENGINE_SPECS[0].defaultIdleHz;
  let gas = 0;
  let boost = 0;
  let gear = 1;
  let gearMode: "auto" | "manual" = "auto";
  let fsmState: EngineFSMState = "OFF";
  let bankL = 0;
  let bankR = 0;
  let shiftFlash = false;
  let mixer: MixerConfig = createDefaultMixer();
  let cpuAuto = false;
  let cpuLoad = 0;
  let agentsMode = false;
  let activeAgents = 0;
  let companion: CompanionCharacter | null = null;
  let touch = { down: false, x: 0.5, y: 0.5, pressure: 0 };
  let external = false;
  let mode: DeckState["mode"] = "stopped";
  let lastError: string | null = null;
  let liveRpm: number | null = null;
  let liveHz: number | null = null;
  let activeChild: ChildProcessWithoutNullStreams | null = null;
  let childToken = 0;
  let killSafetyTimer: ReturnType<typeof setTimeout> | null = null;
  let cpuTimer: ReturnType<typeof setInterval> | null = null;
  let agentsTimer: ReturnType<typeof setInterval> | null = null;
  let prevCpu = sampleCpuSnapshot();
  let lowCpuStreak = 0;

  function computeState(): DeckState {
    const spec = ENGINE_MAP.get(engineId) ?? ENGINE_SPECS[0];
    const idleRpm = Math.max(480, Math.min(1450, idleHz * 11.8));
    const estRpm = Math.round(idleRpm + (spec.maxRpm - idleRpm) * Math.pow(gas, 0.92));
    const estHz = Math.round(idleHz * spec.pitchScale * (1 + 2.45 * gas));
    return {
      running: activeChild !== null && mode !== "stopped",
      mode,
      engineId: spec.id,
      idleHz,
      gas,
      boost,
      effectiveHz: mode === "engine-live" && liveHz !== null ? Math.round(liveHz) : estHz,
      rpm: mode === "engine-live" && liveRpm !== null ? Math.round(liveRpm) : estRpm,
      gear,
      gearMode,
      fsmState: activeChild === null ? "OFF" : fsmState,
      bankL,
      bankR,
      shiftFlash,
      mixer,
      cpuAuto,
      cpuLoad,
      agentsMode,
      activeAgents,
      companion,
      touch,
      external,
      lastError,
    };
  }

  function broadcast(): DeckState {
    const state = computeState();
    bb.realtime.publish(STATE_CHANGED, state);
    return state;
  }

  function clearSafetyTimer() {
    if (killSafetyTimer !== null) {
      clearTimeout(killSafetyTimer);
      killSafetyTimer = null;
    }
  }

  function stopChild(graceful = true) {
    clearSafetyTimer();
    const child = activeChild;
    if (child === null) {
      mode = "stopped";
      fsmState = "OFF";
      gas = 0;
      liveRpm = null;
      liveHz = null;
      companion = null;
      return;
    }

    if (graceful && mode === "engine-live") {
      fsmState = "STOPPING";
      gas = 0;
      const tok = childToken;
      try {
        if (!child.killed && child.stdin.writable) {
          child.stdin.write("stop\n");
        }
      } catch {
        // Ignore broken pipe.
      }
      killSafetyTimer = setTimeout(() => {
        if (tokenActive(tok) && activeChild === child) {
          stopChild(false);
          broadcast();
        }
      }, 2400);
      return;
    }

    childToken += 1;
    activeChild = null;
    mode = "stopped";
    fsmState = "OFF";
    gas = 0;
    liveRpm = null;
    liveHz = null;
    companion = null;
    bankL = 0;
    bankR = 0;
    shiftFlash = false;
    try {
      if (!child.killed && child.stdin.writable) {
        child.stdin.write("kill\n");
        child.stdin.end();
      }
    } catch {
      // Ignore broken pipe during teardown.
    }
    try {
      child.kill("SIGTERM");
    } catch {
      // Ignore already-exited process.
    }
  }

  function tokenActive(tok: number): boolean {
    return tok === childToken;
  }

  function sendLiveCommand(cmd: string) {
    if (activeChild === null || (mode !== "engine-live" && mode !== "companion")) return;
    try {
      if (activeChild.stdin.writable) {
        activeChild.stdin.write(`${cmd}\n`);
      }
    } catch {
      // Exit handler cleans up state.
    }
  }

  function applyMixerToChild() {
    if (mode !== "engine-live") return;
    for (const [band, cfg] of Object.entries(mixer) as Array<[MixerBandId, { gain: number; muted: boolean }]>) {
      sendLiveCommand(`mixer ${band} ${cfg.gain.toFixed(2)}`);
      sendLiveCommand(`mute ${band} ${cfg.muted ? 1 : 0}`);
    }
  }

  function spawnNospeaker(args: string[], nextMode: DeckState["mode"]) {
    stopChild(false);
    lastError = null;
    const bin = resolveNospeakerBinary();
    if (!existsSync(bin)) {
      lastError = `Binary not found: ${bin}`;
      return broadcast();
    }

    const token = ++childToken;
    const fullArgs = external ? [...args, "--external"] : args;
    const child = spawn(bin, fullArgs, { stdio: ["pipe", "pipe", "pipe"] });
    activeChild = child;
    mode = nextMode;
    fsmState = nextMode === "engine-live" ? "CRANKING" : "IDLE";

    let stdoutBuf = "";
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (chunk: string) => {
      if (token !== childToken || nextMode !== "engine-live") return;
      stdoutBuf += chunk;
      let nl = stdoutBuf.indexOf("\n");
      while (nl !== -1) {
        const line = stdoutBuf.slice(0, nl).trim();
        stdoutBuf = stdoutBuf.slice(nl + 1);
        if (line.startsWith("{")) {
          try {
            const parsed = JSON.parse(line) as EngineTick;
            liveRpm = parsed.rpm;
            liveHz = parsed.hz;
            if (typeof parsed.gear === "number") gear = parsed.gear;
            if (parsed.gearMode === "auto" || parsed.gearMode === "manual") gearMode = parsed.gearMode;
            if (parsed.fsmState) fsmState = parsed.fsmState;
            if (typeof parsed.bankL === "number") bankL = parsed.bankL;
            if (typeof parsed.bankR === "number") bankR = parsed.bankR;
            if (typeof parsed.shiftFlash === "boolean") shiftFlash = parsed.shiftFlash;
            bb.realtime.publish(ENGINE_TICK, parsed);
          } catch {
            // Ignore partial line.
          }
        }
        nl = stdoutBuf.indexOf("\n");
      }
    });

    let stderrBuf = "";
    child.stderr.setEncoding("utf8");
    child.stderr.on("data", (chunk: string) => {
      stderrBuf += chunk;
    });

    child.on("error", (err) => {
      if (token !== childToken) return;
      clearSafetyTimer();
      activeChild = null;
      mode = "stopped";
      fsmState = "OFF";
      companion = null;
      lastError = err.message;
      broadcast();
    });

    child.on("exit", (code) => {
      if (token !== childToken) return;
      clearSafetyTimer();
      activeChild = null;
      mode = "stopped";
      fsmState = "OFF";
      gas = 0;
      liveRpm = null;
      liveHz = null;
      companion = null;
      bankL = 0;
      bankR = 0;
      shiftFlash = false;
      if (code !== null && code !== 0) {
        const msg = stderrBuf.trim();
        lastError = msg || `nospeaker exited with code ${code}`;
      }
      broadcast();
    });

    return broadcast();
  }

  function startEngine(opts?: {
    engineId?: string;
    idleHz?: number;
    gas?: number;
    boost?: number;
    external?: boolean;
  }): DeckState {
    if (opts?.engineId !== undefined && ENGINE_MAP.has(opts.engineId)) {
      engineId = opts.engineId;
    }
    if (opts?.idleHz !== undefined) idleHz = Math.round(opts.idleHz);
    if (opts?.gas !== undefined) gas = opts.gas;
    if (opts?.boost !== undefined) boost = opts.boost;
    if (opts?.external !== undefined) external = opts.external;
    const initialGas = gas;
    companion = null;
    spawnNospeaker(["--engine-live", "--engine", engineId, "--idle", String(idleHz)], "engine-live");
    gas = initialGas;
    if (gas > 0) sendLiveCommand(`gas ${gas.toFixed(3)}`);
    if (boost > 0) sendLiveCommand(`boost ${boost.toFixed(3)}`);
    if (gearMode === "manual") sendLiveCommand(`gear ${gear}`);
    applyMixerToChild();
    return broadcast();
  }

  function setEngineParams(opts: {
    engineId?: string;
    idleHz?: number;
    gas?: number;
    boost?: number;
    external?: boolean;
    applyDefaultIdle?: boolean;
  }): DeckState {
    const extChanged = opts.external !== undefined && opts.external !== external;
    let nextEngineChanged = false;
    if (opts.engineId !== undefined && ENGINE_MAP.has(opts.engineId)) {
      nextEngineChanged = opts.engineId !== engineId;
      engineId = opts.engineId;
      if (opts.applyDefaultIdle) {
        idleHz = ENGINE_MAP.get(engineId)!.defaultIdleHz;
      }
    }
    if (opts.idleHz !== undefined) idleHz = Math.round(opts.idleHz);
    if (opts.gas !== undefined) gas = opts.gas;
    if (opts.boost !== undefined) boost = opts.boost;
    if (opts.external !== undefined) external = opts.external;

    if (extChanged && mode === "engine-live") {
      return startEngine();
    }
    if (mode === "engine-live") {
      if (nextEngineChanged) sendLiveCommand(`engine ${engineId}`);
      if (opts.idleHz !== undefined || (nextEngineChanged && opts.applyDefaultIdle)) {
        sendLiveCommand(`idle ${idleHz}`);
      }
      if (opts.gas !== undefined) sendLiveCommand(`gas ${gas.toFixed(3)}`);
      if (opts.boost !== undefined) sendLiveCommand(`boost ${boost.toFixed(3)}`);
    }
    return broadcast();
  }

  function setGear(next: "auto" | number): DeckState {
    if (next === "auto") {
      gearMode = "auto";
      sendLiveCommand("gear auto");
    } else {
      gearMode = "manual";
      gear = Math.max(1, Math.min(6, Math.round(next)));
      sendLiveCommand(`gear ${gear}`);
    }
    return broadcast();
  }

  function setMixerBand(band: MixerBandId, opts: { gain?: number; muted?: boolean }): DeckState {
    const cur = mixer[band];
    const next = {
      gain: opts.gain !== undefined ? Math.max(0, Math.min(1.5, opts.gain)) : cur.gain,
      muted: opts.muted !== undefined ? opts.muted : cur.muted,
    };
    mixer = { ...mixer, [band]: next };
    if (mode === "engine-live") {
      if (opts.gain !== undefined) sendLiveCommand(`mixer ${band} ${next.gain.toFixed(2)}`);
      if (opts.muted !== undefined) sendLiveCommand(`mute ${band} ${next.muted ? 1 : 0}`);
    }
    return broadcast();
  }

  function setTouchInput(next: { down: boolean; x: number; y: number; pressure: number }): DeckState {
    touch = next;
    if (mode === "companion") {
      sendLiveCommand(`touch ${next.x.toFixed(3)} ${next.y.toFixed(3)} ${(next.down ? next.pressure : 0).toFixed(3)}`);
    } else if (mode === "engine-live") {
      const nextBoost = next.down ? next.pressure : 0;
      boost = nextBoost;
      sendLiveCommand(`boost ${nextBoost.toFixed(3)}`);
      if (next.down) {
        const touchGas = Math.min(1, Math.max(0, next.y * 0.65 + next.pressure * 0.45));
        gas = touchGas;
        sendLiveCommand(`gas ${touchGas.toFixed(3)}`);
      }
    }
    return broadcast();
  }

  function updateCpuAuto(enabled: boolean): DeckState {
    cpuAuto = enabled;
    if (cpuTimer !== null) {
      clearInterval(cpuTimer);
      cpuTimer = null;
    }
    if (!enabled) {
      lowCpuStreak = 0;
      return broadcast();
    }

    prevCpu = sampleCpuSnapshot();
    cpuTimer = setInterval(() => {
      const cur = sampleCpuSnapshot();
      const dTotal = cur.total - prevCpu.total;
      const dIdle = cur.idle - prevCpu.idle;
      prevCpu = cur;
      if (dTotal <= 0) return;
      cpuLoad = Math.min(1, Math.max(0, (dTotal - dIdle) / dTotal));

      if (!cpuAuto) return;
      if (cpuLoad > 0.22) {
        lowCpuStreak = 0;
        const targetGas = Math.min(1, Math.max(0.05, (cpuLoad - 0.1) / 0.72));
        const targetBoost = cpuLoad > 0.55 ? Math.min(1, (cpuLoad - 0.55) / 0.45) : 0;
        if (mode === "stopped") {
          startEngine({ gas: targetGas, boost: targetBoost });
        } else if (mode === "engine-live" && !touch.down) {
          setEngineParams({ gas: targetGas, boost: targetBoost });
        }
      } else {
        lowCpuStreak += 1;
        if (lowCpuStreak >= 4 && mode === "engine-live" && fsmState !== "STOPPING" && !touch.down) {
          stopChild(true);
          broadcast();
        } else if (mode === "engine-live" && !touch.down) {
          setEngineParams({ gas: Math.max(0, cpuLoad * 0.4), boost: 0 });
        } else {
          broadcast();
        }
      }
    }, 500);
    return broadcast();
  }

  async function pollActiveAgents() {
    let count = 0;
    try {
      const runningThreads = await bb.sdk.threads.listRunning();
      count = Array.isArray(runningThreads) ? runningThreads.length : 0;
    } catch {
      try {
        const res = await bb.sdk.threads.count({ status: "active" });
        count = typeof res?.total === "number" ? res.total : 0;
      } catch {
        count = 1;
      }
    }
    activeAgents = count;
    if (!agentsMode) return;
    const mappedEngine = engineForAgentCount(Math.max(1, count));
    const agentGas = Math.min(1, count === 0 ? 0 : 0.12 + Math.min(12, count) * 0.065);
    if (mode === "stopped" && count > 0) {
      startEngine({ engineId: mappedEngine, gas: agentGas });
    } else if (mode === "engine-live") {
      setEngineParams({
        engineId: mappedEngine,
        applyDefaultIdle: mappedEngine !== engineId,
        gas: touch.down ? undefined : agentGas,
      });
    } else {
      broadcast();
    }
  }

  function updateAgentsMode(enabled: boolean): DeckState {
    agentsMode = enabled;
    if (agentsTimer !== null) {
      clearInterval(agentsTimer);
      agentsTimer = null;
    }
    if (enabled) {
      void pollActiveAgents();
      agentsTimer = setInterval(() => {
        void pollActiveAgents();
      }, 1500);
    }
    return broadcast();
  }

  function triggerCompanion(character: CompanionCharacter, action?: CompanionAction): DeckState {
    if (action === "stop") {
      stopChild(false);
      return broadcast();
    }
    companion = character;
    if (mode === "companion") {
      sendLiveCommand(character);
      if (action) sendLiveCommand(action);
      return broadcast();
    }
    spawnNospeaker(["--companion", character], "companion");
    if (action && action !== "greet") {
      sendLiveCommand(action);
    }
    return broadcast();
  }

  function playSignalCue(signal: "build-ok" | "build-fail" | "needs-input" | "tick"): DeckState {
    const bin = resolveNospeakerBinary();
    if (!existsSync(bin)) {
      lastError = `Binary not found: ${bin}`;
      return broadcast();
    }
    const args = external ? ["signal", signal, "--external"] : ["signal", signal];
    execFile(bin, args, { timeout: 3000 }, (err) => {
      if (err) {
        lastError = err.message;
        broadcast();
      }
    });
    return broadcast();
  }

  async function probeSensorsCmd(): Promise<SensorsProbe> {
    const bin = resolveNospeakerBinary();
    return await new Promise<SensorsProbe>((resolve, reject) => {
      execFile(bin, ["--sensors", "--json"], { timeout: 4000 }, (err, stdout, stderr) => {
        if (err) {
          reject(new Error(stderr.trim() || err.message));
          return;
        }
        try {
          resolve(sensorsOutputSchema.parse(JSON.parse(stdout.trim())));
        } catch (parseErr) {
          reject(parseErr instanceof Error ? parseErr : new Error(String(parseErr)));
        }
      });
    });
  }

  function blipEngine(): DeckState {
    if (mode !== "engine-live") {
      startEngine({ gas: 0 });
    }
    sendLiveCommand("blip");
    return broadcast();
  }

  bb.rpc.register(rpcContract, {
    get_state: () => computeState(),
    start_engine: (input) => startEngine(input),
    set_engine_params: (input) => setEngineParams(input),
    set_gear: ({ gear: nextGear }) => setGear(nextGear),
    set_mixer: ({ band, gain, muted }) => setMixerBand(band, { gain, muted }),
    set_touch: (input) => setTouchInput(input),
    set_cpu_auto: ({ enabled }) => updateCpuAuto(enabled),
    set_agents_cylinders: ({ enabled }) => updateAgentsMode(enabled),
    trigger_companion: ({ character, action }) => triggerCompanion(character, action),
    play_signal: ({ signal }) => playSignalCue(signal),
    get_sensors: () => probeSensorsCmd(),
    blip: () => blipEngine(),
    play_preset: ({ preset, engineId: nextEngineId, external: ext }) => {
      if (ext !== undefined) external = ext;
      if (nextEngineId && ENGINE_MAP.has(nextEngineId)) engineId = nextEngineId;
      const args = preset === "v8" ? ["--v8", "--engine", engineId] : [`--${preset}`];
      return spawnNospeaker(args, preset);
    },
    stop: () => {
      stopChild(true);
      return broadcast();
    },
    kill_engine: () => {
      stopChild(false);
      return broadcast();
    },
  });

  bb.cli.register({
    name: "v8-deck",
    summary: "Control multi-engine haptic dyno & nospeaker trackpad deck",
    commands: [
      { name: "status", summary: "Show current deck state", usage: "bb v8-deck status" },
      { name: "engines", summary: "List available engine ids", usage: "bb v8-deck engines" },
      { name: "start", summary: "Start live engine", usage: "bb v8-deck start [engineId] [idleHz]" },
      { name: "engine", summary: "Switch active engine", usage: "bb v8-deck engine <id>" },
      { name: "idle", summary: "Set idle frequency (30-160 Hz)", usage: "bb v8-deck idle <hz>" },
      { name: "gas", summary: "Set gas throttle (0.0-1.0)", usage: "bb v8-deck gas <0..1>" },
      { name: "boost", summary: "Set boost pressure (0.0-1.0)", usage: "bb v8-deck boost <0..1>" },
      { name: "gear", summary: "Set gearbox (auto|1..6)", usage: "bb v8-deck gear <auto|1..6>" },
      { name: "blip", summary: "Kick the throttle", usage: "bb v8-deck blip" },
      { name: "preset", summary: "Play preset (v8|valkyries|scifi|scifi-low|sweep)", usage: "bb v8-deck preset <name>" },
      { name: "signal", summary: "Play short haptic signal", usage: "bb v8-deck signal <build-ok|build-fail|needs-input|tick>" },
      { name: "companion", summary: "Start companion (eve|walle|duo)", usage: "bb v8-deck companion <eve|walle|duo> [greet|giggle|crunch|scan|stop]" },
      { name: "stop", summary: "Realistic stop coast-down", usage: "bb v8-deck stop" },
      { name: "kill", summary: "Immediate kill", usage: "bb v8-deck kill" },
    ],
    async run(argv) {
      const [cmd, arg1, arg2] = argv;
      switch (cmd) {
        case undefined:
        case "status":
          return { exitCode: 0, stdout: JSON.stringify(computeState(), null, 2) };
        case "engines":
          return {
            exitCode: 0,
            stdout: ENGINE_SPECS.map((e) => `${e.id.padEnd(14)} ${e.name} (${e.intervalLabel})`).join("\n"),
          };
        case "start": {
          const eng = arg1 && ENGINE_MAP.has(arg1) ? arg1 : undefined;
          const hzRaw = eng ? arg2 : arg1;
          const hz = hzRaw ? Number(hzRaw) : undefined;
          return {
            exitCode: 0,
            stdout: JSON.stringify(
              startEngine({
                engineId: eng,
                idleHz: hz && Number.isFinite(hz) ? hz : undefined,
              }),
            ),
          };
        }
        case "engine": {
          if (!arg1 || !ENGINE_MAP.has(arg1)) {
            return { exitCode: 1, stderr: `Unknown engine id. Run "bb v8-deck engines".` };
          }
          return {
            exitCode: 0,
            stdout: JSON.stringify(setEngineParams({ engineId: arg1, applyDefaultIdle: true })),
          };
        }
        case "idle": {
          const hz = Number(arg1);
          if (!Number.isFinite(hz) || hz < 30 || hz > 160) {
            return { exitCode: 1, stderr: "idle Hz must be between 30 and 160" };
          }
          return { exitCode: 0, stdout: JSON.stringify(setEngineParams({ idleHz: hz })) };
        }
        case "gas": {
          const g = Number(arg1);
          if (!Number.isFinite(g) || g < 0 || g > 1) {
            return { exitCode: 1, stderr: "gas must be between 0 and 1" };
          }
          return { exitCode: 0, stdout: JSON.stringify(setEngineParams({ gas: g })) };
        }
        case "boost": {
          const b = Number(arg1);
          if (!Number.isFinite(b) || b < 0 || b > 1) {
            return { exitCode: 1, stderr: "boost must be between 0 and 1" };
          }
          return { exitCode: 0, stdout: JSON.stringify(setEngineParams({ boost: b })) };
        }
        case "gear": {
          if (arg1 === "auto") return { exitCode: 0, stdout: JSON.stringify(setGear("auto")) };
          const g = Number(arg1);
          if (!Number.isInteger(g) || g < 1 || g > 6) {
            return { exitCode: 1, stderr: "gear must be auto or 1..6" };
          }
          return { exitCode: 0, stdout: JSON.stringify(setGear(g)) };
        }
        case "blip":
          return { exitCode: 0, stdout: JSON.stringify(blipEngine()) };
        case "preset": {
          const parsed = presetSchema.safeParse(arg1);
          if (!parsed.success) {
            return { exitCode: 1, stderr: "preset must be v8 | valkyries | scifi | scifi-low | sweep" };
          }
          const args = parsed.data === "v8" ? ["--v8", "--engine", engineId] : [`--${parsed.data}`];
          return { exitCode: 0, stdout: JSON.stringify(spawnNospeaker(args, parsed.data)) };
        }
        case "signal": {
          const parsed = signalSchema.safeParse(arg1);
          if (!parsed.success) {
            return { exitCode: 1, stderr: "signal must be build-ok | build-fail | needs-input | tick" };
          }
          return { exitCode: 0, stdout: JSON.stringify(playSignalCue(parsed.data)) };
        }
        case "companion": {
          const ch = companionCharSchema.safeParse(arg1 ?? "duo");
          if (!ch.success) {
            return { exitCode: 1, stderr: "companion must be eve | walle | duo" };
          }
          const act = arg2 ? companionActionSchema.safeParse(arg2) : null;
          return {
            exitCode: 0,
            stdout: JSON.stringify(triggerCompanion(ch.data, act?.success ? act.data : undefined)),
          };
        }
        case "stop":
          stopChild(true);
          return { exitCode: 0, stdout: JSON.stringify(broadcast()) };
        case "kill":
          stopChild(false);
          return { exitCode: 0, stdout: JSON.stringify(broadcast()) };
        default:
          return { exitCode: 1, stderr: `Unknown command: ${cmd}` };
      }
    },
  });

  bb.onDispose(() => {
    if (cpuTimer !== null) clearInterval(cpuTimer);
    if (agentsTimer !== null) clearInterval(agentsTimer);
    stopChild(false);
    bb.log.info("v8-deck disposed");
  });
}
