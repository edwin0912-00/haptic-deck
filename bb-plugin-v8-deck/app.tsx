import { useCallback, useEffect, useRef, useState } from "react";
import { definePluginApp, useRealtime, useRpc } from "@get-bb/plugin-sdk/app";
import {
  createDefaultMixer,
  ENGINE_MAP,
  ENGINE_SPECS,
  MIXER_BANDS,
  type CompanionAction,
  type CompanionCharacter,
  type EngineCategory,
  type EngineFSMState,
  type MixerBandId,
  type SignalKind,
} from "./engines";
import { EngineVisualizer } from "./EngineVisualizer";
import type { DeckState, EngineTick, PresetMode, SensorsProbe, rpcContract } from "./server";
import { Button } from "@/components/ui/button";
import { Icon } from "@/components/ui/icon";
import { cn } from "@/lib/utils";

const CATEGORIES: EngineCategory[] = ["4-5 cyl", "6 cyl & Rotary", "V8 & W8", "V10", "V12 & W12"];
const FSM_SEQUENCE: EngineFSMState[] = [
  "CRANKING",
  "IGNITION",
  "CATCH",
  "WARMUP",
  "IDLE",
  "CRUISE",
  "PULL",
  "STOPPING",
];

const IDLE_PRESETS = [
  { label: "Lope 45 Hz", hz: 45 },
  { label: "Muscle 54 Hz", hz: 54 },
  { label: "Street 62 Hz", hz: 62 },
  { label: "High Cam 88 Hz", hz: 88 },
] as const;

const GAS_PRESETS = [
  { label: "Idle 0%", gas: 0 },
  { label: "Cruise 30%", gas: 0.3 },
  { label: "Pull 65%", gas: 0.65 },
  { label: "WOT 100%", gas: 1.0 },
] as const;

const SOUND_PRESETS: Array<{ id: PresetMode; label: string; hint: string }> = [
  { id: "v8", label: "Engine Demo", hint: "Idle + rev + stop" },
  { id: "valkyries", label: "Політ валькірій", hint: "Wagner motif" },
  { id: "scifi", label: "Sci-Fi PC", hint: "6 space cues" },
  { id: "scifi-low", label: "Крх-Крх Low", hint: "Low crunch" },
  { id: "sweep", label: "Sweep 100–4k", hint: "5s tone test" },
];

const SIGNALS: Array<{ id: SignalKind; label: string }> = [
  { id: "build-ok", label: "Build OK" },
  { id: "build-fail", label: "Build Fail" },
  { id: "needs-input", label: "Needs Input" },
  { id: "tick", label: "Detent Tick" },
];

function useDeckState(tickRef: React.MutableRefObject<EngineTick | null>) {
  const rpc = useRpc<typeof rpcContract>();
  const [state, setState] = useState<DeckState | null>(null);
  const [error, setError] = useState<string | null>(null);

  const refetch = useCallback(() => {
    rpc.call("get_state").then(
      (next) => {
        setState(next);
        setError(next.lastError);
      },
      (cause) => {
        setError(cause instanceof Error ? cause.message : String(cause));
      },
    );
  }, [rpc]);

  useEffect(() => {
    refetch();
  }, [refetch]);

  useRealtime("deck-state", (payload) => {
    if (payload && typeof payload === "object" && "mode" in payload && "running" in payload) {
      const next = payload as DeckState;
      setState(next);
      setError(next.lastError);
      if (!next.running) tickRef.current = null;
    } else {
      refetch();
    }
  });

  useRealtime("engine-tick", (payload) => {
    if (payload && typeof payload === "object" && "rpm" in payload && "crankDeg" in payload) {
      const tick = payload as EngineTick;
      tickRef.current = tick;
      setState((prev) =>
        prev && prev.running && prev.mode === "engine-live"
          ? {
              ...prev,
              rpm: Math.round(tick.rpm),
              effectiveHz: Math.round(tick.hz),
              gear: tick.gear ?? prev.gear,
              gearMode: tick.gearMode ?? prev.gearMode,
              fsmState: tick.fsmState ?? prev.fsmState,
              boost: tick.boost ?? prev.boost,
              bankL: tick.bankL ?? prev.bankL,
              bankR: tick.bankR ?? prev.bankR,
              shiftFlash: tick.shiftFlash ?? prev.shiftFlash,
            }
          : prev,
      );
    }
  });

  return { rpc, state, setState, error, setError, refetch };
}

function useDeckBadge() {
  const tickRef = useRef<EngineTick | null>(null);
  const { state } = useDeckState(tickRef);
  if (!state?.running) return null;
  const spec = ENGINE_MAP.get(state.engineId);
  return {
    text: state.mode === "engine-live" ? (spec?.shortName.slice(0, 8) ?? "RUN") : state.mode.slice(0, 6).toUpperCase(),
    tone: "warning" as const,
    label: `V8 Deck active (${state.engineId})`,
  };
}

function V8DeckPage() {
  const tickRef = useRef<EngineTick | null>(null);
  const { rpc, state, setState, error, setError } = useDeckState(tickRef);
  const [pedalHeld, setPedalHeld] = useState(false);
  const [selectedCategory, setSelectedCategory] = useState<EngineCategory | "ALL">("ALL");
  const [padPressure, setPadPressure] = useState(0.45);
  const [padActive, setPadActive] = useState(false);
  const [padPos, setPadPos] = useState({ x: 0.5, y: 0.5 });
  const [sensors, setSensors] = useState<SensorsProbe | null>(null);
  const throttleTimerRef = useRef<number | null>(null);
  const touchTimerRef = useRef<number | null>(null);

  const applyUpdate = useCallback(
    (promise: Promise<DeckState>) => {
      promise.then(
        (next) => {
          setState(next);
          setError(next.lastError);
        },
        (cause) => {
          setError(cause instanceof Error ? cause.message : String(cause));
        },
      );
    },
    [setError, setState],
  );

  const engineId = state?.engineId ?? ENGINE_SPECS[0].id;
  const spec = ENGINE_MAP.get(engineId) ?? ENGINE_SPECS[0];
  const idleHz = state?.idleHz ?? spec.defaultIdleHz;
  const gas = state?.gas ?? 0;
  const boost = state?.boost ?? 0;
  const running = state?.running ?? false;
  const isLiveEngine = running && state?.mode === "engine-live";
  const effectiveHz = state?.effectiveHz ?? Math.round(idleHz * spec.pitchScale * (1 + 2.45 * gas));
  const rpm = state?.rpm ?? Math.round(idleHz * 11.8);
  const gear = state?.gear ?? 1;
  const gearMode = state?.gearMode ?? "auto";
  const fsmState = state?.fsmState ?? "OFF";
  const shiftFlash = state?.shiftFlash ?? false;
  const mixer = state?.mixer ?? createDefaultMixer();
  const cpuAuto = state?.cpuAuto ?? false;
  const cpuLoad = state?.cpuLoad ?? 0;
  const agentsMode = state?.agentsMode ?? false;
  const activeAgents = state?.activeAgents ?? 0;
  const companion = state?.companion ?? null;
  const external = state?.external ?? false;

  const updateIdleHz = (nextHz: number) => {
    const clamped = Math.min(160, Math.max(30, Math.round(nextHz)));
    setState((prev) => (prev ? { ...prev, idleHz: clamped } : prev));
    if (throttleTimerRef.current !== null) window.clearTimeout(throttleTimerRef.current);
    throttleTimerRef.current = window.setTimeout(() => {
      applyUpdate(rpc.call("set_engine_params", { idleHz: clamped }));
    }, 25);
  };

  const updateGas = (nextGas: number) => {
    const clamped = Math.min(1, Math.max(0, nextGas));
    setState((prev) => (prev ? { ...prev, gas: clamped } : prev));
    if (throttleTimerRef.current !== null) window.clearTimeout(throttleTimerRef.current);
    throttleTimerRef.current = window.setTimeout(() => {
      applyUpdate(rpc.call("set_engine_params", { gas: clamped }));
    }, 20);
  };

  const updateBoost = (nextBoost: number) => {
    const clamped = Math.min(1, Math.max(0, nextBoost));
    setState((prev) => (prev ? { ...prev, boost: clamped } : prev));
    applyUpdate(rpc.call("set_engine_params", { boost: clamped }));
  };

  const sendTouch = useCallback(
    (down: boolean, x: number, y: number, pressure: number) => {
      setPadPos({ x, y });
      if (touchTimerRef.current !== null) window.clearTimeout(touchTimerRef.current);
      touchTimerRef.current = window.setTimeout(() => {
        applyUpdate(rpc.call("set_touch", { down, x, y, pressure }));
      }, down ? 18 : 0);
    },
    [applyUpdate, rpc],
  );

  const handlePadPointer = (e: React.PointerEvent<HTMLDivElement>, forceDown?: boolean) => {
    const rect = e.currentTarget.getBoundingClientRect();
    const x = Math.min(1, Math.max(0, (e.clientX - rect.left) / Math.max(1, rect.width)));
    const y = Math.min(1, Math.max(0, 1 - (e.clientY - rect.top) / Math.max(1, rect.height)));
    const down = forceDown ?? padActive;
    const pressure = down ? (e.shiftKey ? Math.max(0.85, padPressure) : e.pressure > 0 && e.pressure < 1 ? e.pressure : padPressure) : 0;
    sendTouch(down, x, y, pressure);
  };

  const selectEngine = (nextId: string) => {
    const nextSpec = ENGINE_MAP.get(nextId);
    if (!nextSpec) return;
    if (!isLiveEngine) {
      applyUpdate(
        rpc.call("start_engine", {
          engineId: nextId,
          idleHz: nextSpec.defaultIdleHz,
          gas,
          boost,
          external,
        }),
      );
    } else {
      applyUpdate(
        rpc.call("set_engine_params", {
          engineId: nextId,
          applyDefaultIdle: true,
        }),
      );
    }
  };

  const pressGasPedal = () => {
    setPedalHeld(true);
    if (!isLiveEngine) {
      applyUpdate(rpc.call("start_engine", { engineId, idleHz, gas: 1.0, boost, external }));
    } else {
      applyUpdate(rpc.call("set_engine_params", { gas: 1.0 }));
    }
  };

  const releaseGasPedal = () => {
    if (!pedalHeld) return;
    setPedalHeld(false);
    if (isLiveEngine) {
      applyUpdate(rpc.call("set_engine_params", { gas: 0 }));
    }
  };

  const probeSensors = () => {
    rpc.call("get_sensors").then(
      (res) => setSensors(res),
      (cause) => setError(cause instanceof Error ? cause.message : String(cause)),
    );
  };

  const rpmRatio = Math.min(1, Math.max(0, (rpm - 450) / Math.max(2000, spec.maxRpm - 450)));
  const litBars = running ? Math.max(2, Math.round(rpmRatio * 24)) : 0;

  const visibleEngines =
    selectedCategory === "ALL"
      ? ENGINE_SPECS
      : ENGINE_SPECS.filter((item) => item.category === selectedCategory);

  return (
    <div className="h-full min-h-0 flex-1 overflow-y-auto">
      <div className="mx-auto box-border w-full max-w-5xl space-y-4 px-4 pb-6 pt-3 md:px-5 md:pt-4">
        {/* Live Synchronized Engine Canvas + Tachometer + FSM */}
        <section className="rounded-xl border border-border bg-card p-4 shadow-sm">
          <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
            <div className="flex items-center gap-2">
              <span
                className={cn(
                  "inline-block size-2.5 rounded-full",
                  fsmState === "STOPPING"
                    ? "animate-pulse bg-red-500"
                    : running
                      ? "animate-pulse bg-amber-500"
                      : "bg-muted-foreground/40",
                )}
              />
              <span className="font-mono text-xs font-semibold uppercase tracking-wider text-muted-foreground">
                {running ? `${spec.name} · ${fsmState}` : `${spec.name} · STANDBY`}
              </span>
            </div>
            <div className="flex flex-wrap items-center gap-1.5">
              <Button
                variant={cpuAuto ? "default" : "outline"}
                size="sm"
                onClick={() => applyUpdate(rpc.call("set_cpu_auto", { enabled: !cpuAuto }))}
              >
                CPU Auto {cpuAuto ? `${Math.round(cpuLoad * 100)}%` : "OFF"}
              </Button>
              <Button
                variant={agentsMode ? "default" : "outline"}
                size="sm"
                onClick={() => applyUpdate(rpc.call("set_agents_cylinders", { enabled: !agentsMode }))}
              >
                Agents=Cyls {agentsMode ? `(${activeAgents})` : "OFF"}
              </Button>
              <Button
                variant={external ? "default" : "outline"}
                size="sm"
                onClick={() => applyUpdate(rpc.call("set_engine_params", { external: !external }))}
              >
                {external ? "External: ON" : "Built-in"}
              </Button>
            </div>
          </div>

          {/* Starter / Stop FSM Pipeline Strip */}
          <div className="mb-3 flex flex-wrap items-center gap-1">
            {FSM_SEQUENCE.map((step) => {
              const active = running && fsmState === step;
              return (
                <span
                  key={step}
                  className={cn(
                    "rounded px-1.5 py-0.5 font-mono text-[10px] font-semibold transition-colors",
                    active
                      ? step === "STOPPING"
                        ? "bg-red-500/20 text-red-400 ring-1 ring-red-500/50"
                        : step === "CRANKING" || step === "IGNITION"
                          ? "bg-amber-500/20 text-amber-400 ring-1 ring-amber-500/50"
                          : "bg-emerald-500/20 text-emerald-400 ring-1 ring-emerald-500/50"
                      : "bg-muted/60 text-muted-foreground/60",
                  )}
                >
                  {step}
                </span>
              );
            })}
          </div>

          <EngineVisualizer
            spec={spec}
            running={running}
            rpm={rpm}
            hz={effectiveHz}
            gas={gas}
            boost={boost}
            gear={gear}
            gearMode={gearMode}
            fsmState={fsmState}
            shiftFlash={shiftFlash}
            tickRef={tickRef}
          />

          <div className="mt-3 grid grid-cols-2 gap-2.5 sm:grid-cols-5">
            <div className="rounded-lg border border-border bg-background/60 p-2.5">
              <div className="text-[11px] font-medium uppercase tracking-wider text-muted-foreground">Тахометр</div>
              <div className="mt-0.5 font-mono text-xl font-bold tabular-nums">
                {running ? rpm : 0}
                <span className="ml-1 text-xs font-normal text-muted-foreground">RPM</span>
              </div>
            </div>
            <div className="rounded-lg border border-border bg-background/60 p-2.5">
              <div className="text-[11px] font-medium uppercase tracking-wider text-muted-foreground">Звук / Мотор</div>
              <div className="mt-0.5 font-mono text-xl font-bold tabular-nums">
                {running ? effectiveHz : idleHz}
                <span className="ml-1 text-xs font-normal text-muted-foreground">Hz</span>
              </div>
            </div>
            <div className="rounded-lg border border-border bg-background/60 p-2.5">
              <div className="text-[11px] font-medium uppercase tracking-wider text-muted-foreground">Газ / Boost</div>
              <div className="mt-0.5 font-mono text-xl font-bold tabular-nums">
                {Math.round(gas * 100)}%
                <span className="ml-1.5 text-xs font-semibold text-sky-400">+{Math.round(boost * 100)}%</span>
              </div>
            </div>
            <div className="rounded-lg border border-border bg-background/60 p-2.5">
              <div className="text-[11px] font-medium uppercase tracking-wider text-muted-foreground">КПП (6-ступ.)</div>
              <div className="mt-0.5 flex items-baseline gap-1.5 font-mono text-xl font-bold tabular-nums">
                <span className={shiftFlash ? "text-orange-400" : ""}>G{gear}</span>
                <span className="text-[11px] font-semibold uppercase text-muted-foreground">{gearMode}</span>
              </div>
            </div>
            <div className="col-span-2 rounded-lg border border-border bg-background/60 p-2.5 sm:col-span-1">
              <div className="text-[11px] font-medium uppercase tracking-wider text-muted-foreground">Специфіка</div>
              <div className="mt-1 truncate font-mono text-xs font-semibold text-foreground">{spec.intervalLabel}</div>
              <div className="truncate text-[11px] text-muted-foreground">{spec.specNote}</div>
            </div>
          </div>

          {/* 24-segment Tachometer LED strip */}
          <div className="mt-3 flex gap-1" aria-label="Tachometer bar">
            {Array.from({ length: 24 }, (_, idx) => {
              const lit = idx < litBars;
              const colorClass = !lit
                ? "bg-muted"
                : idx >= 19
                  ? "bg-red-500"
                  : idx >= 13
                    ? "bg-amber-500"
                    : "bg-emerald-500";
              return <div key={idx} className={cn("h-2.5 flex-1 rounded-sm transition-colors", colorClass)} />;
            })}
          </div>

          {/* Ignition + Coast Stop + Kill + Gas Pedal + Blip Controls */}
          <div className="mt-3 grid grid-cols-2 gap-2 sm:grid-cols-4">
            {isLiveEngine ? (
              <Button variant="destructive" size="lg" className="font-semibold" onClick={() => applyUpdate(rpc.call("stop"))}>
                <Icon name="Square" className="size-4" />
                {fsmState === "STOPPING" ? "COASTING..." : "СТОП (Coast)"}
              </Button>
            ) : (
              <Button
                size="lg"
                className="font-semibold"
                onClick={() => applyUpdate(rpc.call("start_engine", { engineId, idleHz, gas, boost, external }))}
              >
                <Icon name="Play" className="size-4" />
                СТАРТ ({spec.shortName})
              </Button>
            )}

            <Button
              variant={pedalHeld ? "destructive" : "secondary"}
              size="lg"
              className="select-none font-semibold"
              onPointerDown={pressGasPedal}
              onPointerUp={releaseGasPedal}
              onPointerLeave={releaseGasPedal}
              onPointerCancel={releaseGasPedal}
            >
              {pedalHeld ? "ГАЗ 100%" : "ТРИМАЙ ГАЗ"}
            </Button>

            <Button variant="outline" size="lg" className="font-semibold" onClick={() => applyUpdate(rpc.call("blip"))}>
              ПЕРЕГАЗОВКА
            </Button>

            <Button variant="outline" size="lg" className="font-semibold" onClick={() => applyUpdate(rpc.call("kill_engine"))}>
              KILL (Instant)
            </Button>
          </div>

          {/* 6-Speed Gearbox Bar */}
          <div className="mt-3 flex flex-wrap items-center justify-between gap-2 rounded-lg border border-border bg-background/50 p-2.5">
            <div className="flex items-center gap-2">
              <span className="font-mono text-xs font-semibold uppercase text-muted-foreground">Gearbox</span>
              <Button
                variant={gearMode === "auto" ? "default" : "outline"}
                size="sm"
                onClick={() => applyUpdate(rpc.call("set_gear", { gear: "auto" }))}
              >
                AUTO
              </Button>
              <Button
                variant={gearMode === "manual" ? "default" : "outline"}
                size="sm"
                onClick={() => applyUpdate(rpc.call("set_gear", { gear }))}
              >
                MANUAL
              </Button>
            </div>
            <div className="flex items-center gap-1">
              {[1, 2, 3, 4, 5, 6].map((g) => (
                <Button
                  key={g}
                  variant={gear === g ? "default" : "outline"}
                  size="sm"
                  className={cn("w-9 font-mono font-bold", gear === g && shiftFlash && "ring-2 ring-orange-400")}
                  onClick={() => applyUpdate(rpc.call("set_gear", { gear: g }))}
                >
                  {g}
                </Button>
              ))}
            </div>
          </div>
        </section>

        {error ? (
          <div role="alert" className="rounded-lg border border-destructive/50 bg-destructive/10 px-3 py-2 text-sm text-destructive">
            {error}
          </div>
        ) : null}

        {/* Touchpad Force-Pressure Pad & 7-Band Mixer */}
        <div className="grid grid-cols-1 gap-4 lg:grid-cols-2">
          {/* Interactive Touchpad / Force Pressure Pad */}
          <section className="rounded-xl border border-border bg-card p-4">
            <div className="mb-2 flex items-center justify-between gap-2">
              <div>
                <h2 className="text-sm font-semibold">Touchpad / Force Pressure Pad</h2>
                <p className="text-xs text-muted-foreground">
                  Drag & hold (X=steer/pitch, Y=throttle/vibrato) · Scroll/Slider adjusts Force pressure
                </p>
              </div>
              <span className="font-mono text-xs font-semibold text-sky-400">
                P: {Math.round((padActive ? padPressure : boost) * 100)}%
              </span>
            </div>

            <div
              role="application"
              aria-label="Interactive Force Touchpad"
              onPointerDown={(e) => {
                e.currentTarget.setPointerCapture(e.pointerId);
                setPadActive(true);
                handlePadPointer(e, true);
              }}
              onPointerMove={(e) => {
                if (padActive) handlePadPointer(e, true);
              }}
              onPointerUp={(e) => {
                setPadActive(false);
                handlePadPointer(e, false);
              }}
              onPointerCancel={(e) => {
                setPadActive(false);
                handlePadPointer(e, false);
              }}
              onWheel={(e) => {
                e.preventDefault();
                const nextP = Math.min(1, Math.max(0.05, padPressure + (e.deltaY < 0 ? 0.06 : -0.06)));
                setPadPressure(nextP);
                if (padActive) sendTouch(true, padPos.x, padPos.y, nextP);
                else updateBoost(nextP);
              }}
              className={cn(
                "relative h-44 w-full cursor-crosshair select-none overflow-hidden rounded-lg border transition-colors",
                padActive ? "border-sky-500 bg-sky-950/30" : "border-border bg-zinc-950/90",
              )}
            >
              <div
                className="pointer-events-none absolute -translate-x-1/2 -translate-y-1/2 rounded-full border-2 transition-all duration-75"
                style={{
                  left: `${padPos.x * 100}%`,
                  top: `${(1 - padPos.y) * 100}%`,
                  width: `${26 + (padActive ? padPressure : 0.2) * 58}px`,
                  height: `${26 + (padActive ? padPressure : 0.2) * 58}px`,
                  borderColor: padActive ? "rgba(56, 189, 248, 0.95)" : "rgba(255,255,255,0.22)",
                  background: padActive ? `rgba(56, 189, 248, ${0.12 + padPressure * 0.28})` : "transparent",
                }}
              />
              <div className="pointer-events-none absolute bottom-2 left-3 font-mono text-[10px] text-zinc-400">
                X:{padPos.x.toFixed(2)} Y:{padPos.y.toFixed(2)} · {companion ? `COMPANION:${companion.toUpperCase()}` : "ENGINE BOOST/GAS"}
              </div>
            </div>

            <div className="mt-2.5 flex items-center gap-3">
              <span className="text-xs font-medium text-muted-foreground">Force Pressure</span>
              <input
                type="range"
                min={0}
                max={100}
                value={Math.round(padPressure * 100)}
                onChange={(e) => {
                  const p = Number(e.target.value) / 100;
                  setPadPressure(p);
                  updateBoost(p);
                }}
                aria-label="Simulated Force Touch Pressure"
                className="flex-1 cursor-pointer accent-sky-500"
              />
              <Button variant="outline" size="sm" onClick={() => { setPadPressure(0); updateBoost(0); }}>
                0%
              </Button>
            </div>
          </section>

          {/* 7-Band Haptic Mixer */}
          <section className="rounded-xl border border-border bg-card p-4">
            <div className="mb-2 flex items-center justify-between">
              <div>
                <h2 className="text-sm font-semibold">7-Band Haptic Mixer</h2>
                <p className="text-xs text-muted-foreground">CANON-HD-01: Mute знижує рівень без підсилення інших смуг</p>
              </div>
            </div>
            <div className="space-y-2">
              {MIXER_BANDS.map((band) => {
                const cfg = mixer[band.id] ?? { gain: 1.0, muted: false };
                return (
                  <div key={band.id} className="flex items-center gap-2.5">
                    <span className="w-20 truncate text-xs font-semibold" title={band.hint}>
                      {band.label}
                    </span>
                    <input
                      type="range"
                      min={0}
                      max={150}
                      value={Math.round(cfg.gain * 100)}
                      onChange={(e) =>
                        applyUpdate(
                          rpc.call("set_mixer", {
                            band: band.id as MixerBandId,
                            gain: Number(e.target.value) / 100,
                          }),
                        )
                      }
                      aria-label={`${band.label} gain`}
                      className="flex-1 cursor-pointer accent-primary"
                    />
                    <span className="w-10 text-right font-mono text-[11px] tabular-nums text-muted-foreground">
                      {Math.round(cfg.gain * 100)}%
                    </span>
                    <Button
                      variant={cfg.muted ? "destructive" : "outline"}
                      size="sm"
                      className="h-7 px-2 font-mono text-[10px]"
                      onClick={() =>
                        applyUpdate(
                          rpc.call("set_mixer", {
                            band: band.id as MixerBandId,
                            muted: !cfg.muted,
                          }),
                        )
                      }
                    >
                      {cfg.muted ? "MUTED" : "MUTE"}
                    </Button>
                  </div>
                );
              })}
            </div>
          </section>
        </div>

        {/* Companion (EVE / WALL·E / DUO) + Signals + Sensors */}
        <section className="rounded-xl border border-border bg-card p-4">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div>
              <h2 className="text-sm font-semibold">Companion (EVE / WALL·E) & Everyday Signals</h2>
              <p className="text-xs text-muted-foreground">
                Запуск компаньйона, жестів реагування, системних сигналів та перевірка датчиків MacBook
              </p>
            </div>
            <Button variant="outline" size="sm" onClick={probeSensors}>
              Probe Sensors
            </Button>
          </div>

          <div className="mt-3 flex flex-wrap items-center gap-2">
            {(["eve", "walle", "duo"] as CompanionCharacter[]).map((ch) => (
              <Button
                key={ch}
                variant={companion === ch && running ? "default" : "outline"}
                size="sm"
                onClick={() => applyUpdate(rpc.call("trigger_companion", { character: ch, action: "greet" }))}
              >
                {ch === "eve" ? "EVE" : ch === "walle" ? "WALL·E" : "EVE ↔ WALL·E"}
              </Button>
            ))}
            <span className="mx-1 text-muted-foreground">|</span>
            {(["greet", "giggle", "crunch", "scan", "stop"] as CompanionAction[]).map((act) => (
              <Button
                key={act}
                variant={act === "stop" ? "ghost" : "secondary"}
                size="sm"
                onClick={() =>
                  applyUpdate(
                    rpc.call("trigger_companion", {
                      character: companion ?? "duo",
                      action: act,
                    }),
                  )
                }
              >
                {act}
              </Button>
            ))}
          </div>

          <div className="mt-3 flex flex-wrap items-center gap-2">
            <span className="text-xs font-medium text-muted-foreground">Signals:</span>
            {SIGNALS.map((sig) => (
              <Button
                key={sig.id}
                variant="outline"
                size="sm"
                onClick={() => applyUpdate(rpc.call("play_signal", { signal: sig.id }))}
              >
                {sig.label}
              </Button>
            ))}
          </div>

          {sensors ? (
            <div className="mt-3 rounded-lg border border-border bg-background/60 p-2.5 font-mono text-[11px] text-muted-foreground">
              Lid: {sensors.lid.connected ? `${sensors.lid.angleDeg ?? "?"}° (${sensors.lid.status})` : "n/a"} · Touch:{" "}
              {sensors.touch.devices} dev(s) · SPU IMU: {sensors.imu.devices} dev(s) [{sensors.imu.status}]
            </div>
          ) : null}
        </section>

        {/* Engine Garage Selector */}
        <section className="rounded-xl border border-border bg-card p-4">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div>
              <h2 className="text-sm font-semibold">Гараж двигунів ({ENGINE_SPECS.length} конфігурацій)</h2>
              <p className="text-xs text-muted-foreground">
                Перемикай на льоту: різна геометрія, інерція маховика, кут розвалу та нерівномірність спалаху
              </p>
            </div>
            <div className="flex flex-wrap gap-1">
              <Button variant={selectedCategory === "ALL" ? "default" : "outline"} size="sm" onClick={() => setSelectedCategory("ALL")}>
                Всі
              </Button>
              {CATEGORIES.map((cat) => (
                <Button
                  key={cat}
                  variant={selectedCategory === cat ? "default" : "outline"}
                  size="sm"
                  onClick={() => setSelectedCategory(cat)}
                >
                  {cat}
                </Button>
              ))}
            </div>
          </div>

          <div className="mt-3 grid grid-cols-1 gap-2 sm:grid-cols-2 lg:grid-cols-3">
            {visibleEngines.map((item) => {
              const active = item.id === engineId;
              return (
                <button
                  key={item.id}
                  type="button"
                  onClick={() => selectEngine(item.id)}
                  className={cn(
                    "flex flex-col items-start rounded-lg border px-3 py-2 text-left transition-colors",
                    active ? "border-primary bg-primary/10 text-foreground" : "border-border bg-background/50 text-foreground hover:bg-muted/60",
                  )}
                >
                  <div className="flex w-full items-center justify-between gap-2">
                    <span className="truncate text-xs font-semibold">{item.name}</span>
                    <span className="shrink-0 rounded bg-muted px-1.5 py-0.5 font-mono text-[10px] font-medium text-muted-foreground">
                      {item.layout === "rotary" ? "ROT" : `${item.layout.toUpperCase()}${item.cylinders}`}
                    </span>
                  </div>
                  <span className="mt-0.5 truncate font-mono text-[10px] text-amber-500/90">{item.intervalLabel}</span>
                  <span className="truncate text-[11px] text-muted-foreground">{item.specNote}</span>
                </button>
              );
            })}
          </div>
        </section>

        {/* Idle Frequency & Throttle Sliders */}
        <div className="grid grid-cols-1 gap-4 md:grid-cols-2">
          <section className="rounded-xl border border-border bg-card p-4">
            <div className="flex items-center justify-between gap-2">
              <div>
                <h2 className="text-sm font-semibold">Частота Idle ({idleHz} Hz)</h2>
                <p className="text-xs text-muted-foreground">~{Math.round(idleHz * 11.8)} RPM базового холостого ходу</p>
              </div>
              <div className="flex items-center gap-1.5">
                <Button variant="outline" size="sm" onClick={() => updateIdleHz(idleHz - 5)}>
                  −5
                </Button>
                <Button variant="outline" size="sm" onClick={() => updateIdleHz(idleHz + 5)}>
                  +5
                </Button>
              </div>
            </div>

            <input
              type="range"
              min={30}
              max={140}
              step={1}
              value={idleHz}
              onChange={(e) => updateIdleHz(Number(e.target.value))}
              aria-label="Idle frequency in Hz"
              className="mt-3 w-full cursor-pointer accent-primary"
            />

            <div className="mt-2.5 flex flex-wrap gap-1.5">
              {IDLE_PRESETS.map((preset) => (
                <Button
                  key={preset.hz}
                  variant={Math.abs(idleHz - preset.hz) <= 2 ? "default" : "outline"}
                  size="sm"
                  onClick={() => updateIdleHz(preset.hz)}
                >
                  {preset.label}
                </Button>
              ))}
            </div>
          </section>

          <section className="rounded-xl border border-border bg-card p-4">
            <div className="flex items-center justify-between gap-2">
              <div>
                <h2 className="text-sm font-semibold">Газ / Throttle ({Math.round(gas * 100)}%)</h2>
                <p className="text-xs text-muted-foreground">Фіксує оберти до {spec.maxRpm} RPM</p>
              </div>
              <Button variant="ghost" size="sm" onClick={() => updateGas(0)}>
                Скинути
              </Button>
            </div>

            <input
              type="range"
              min={0}
              max={100}
              step={1}
              value={Math.round(gas * 100)}
              onChange={(e) => updateGas(Number(e.target.value) / 100)}
              aria-label="Gas throttle percentage"
              className="mt-3 w-full cursor-pointer accent-primary"
            />

            <div className="mt-2.5 flex flex-wrap gap-1.5">
              {GAS_PRESETS.map((preset) => (
                <Button
                  key={preset.label}
                  variant={Math.abs(gas - preset.gas) < 0.05 ? "default" : "outline"}
                  size="sm"
                  onClick={() => {
                    if (!isLiveEngine && preset.gas > 0) {
                      applyUpdate(rpc.call("start_engine", { engineId, idleHz, gas: preset.gas, boost, external }));
                    } else {
                      updateGas(preset.gas);
                    }
                  }}
                >
                  {preset.label}
                </Button>
              ))}
            </div>
          </section>
        </div>

        {/* Sound Presets Deck */}
        <section className="rounded-xl border border-border bg-card p-4">
          <div className="flex items-center justify-between">
            <h2 className="text-sm font-semibold">Звукова дека (nospeaker)</h2>
            {running ? (
              <Button variant="ghost" size="sm" onClick={() => applyUpdate(rpc.call("stop"))}>
                Зупинити
              </Button>
            ) : null}
          </div>
          <div className="mt-3 grid grid-cols-2 gap-2 sm:grid-cols-5">
            {SOUND_PRESETS.map((preset) => (
              <Button
                key={preset.id}
                variant={state?.mode === preset.id && running ? "default" : "outline"}
                className="h-auto flex-col items-start gap-0.5 px-3 py-2 text-left"
                onClick={() => applyUpdate(rpc.call("play_preset", { preset: preset.id, engineId, external }))}
              >
                <span className="text-xs font-semibold">{preset.label}</span>
                <span className="text-[11px] opacity-75">{preset.hint}</span>
              </Button>
            ))}
          </div>
        </section>
      </div>
    </div>
  );
}

export default definePluginApp((app) => {
  app.slots.navPanel({
    id: "v8-deck",
    title: "V8 Deck",
    icon: "Play",
    path: "v8-deck",
    component: V8DeckPage,
    experimental_useBadge: useDeckBadge,
  });
});
