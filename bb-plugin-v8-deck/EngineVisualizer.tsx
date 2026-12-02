import { useEffect, useRef } from "react";
import type { EngineFSMState, EngineSpec, GearMode } from "./engines";
import type { EngineTick } from "./server";

interface EngineVisualizerProps {
  spec: EngineSpec;
  running: boolean;
  rpm: number;
  hz: number;
  gas: number;
  boost: number;
  gear: number;
  gearMode: GearMode;
  fsmState: EngineFSMState;
  shiftFlash: boolean;
  tickRef: React.MutableRefObject<EngineTick | null>;
}

const DEG2RAD = Math.PI / 180;

export function EngineVisualizer({
  spec,
  running,
  rpm,
  hz,
  gas,
  boost,
  gear,
  gearMode,
  fsmState,
  shiftFlash,
  tickRef,
}: EngineVisualizerProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const simRef = useRef({
    crankDeg: 0,
    lastTs: 0,
    lastFiringIdx: -1,
    flashHeat: new Float32Array(16),
    wave: new Float32Array(96),
    waveIdx: 0,
  });

  useEffect(() => {
    let raf = 0;
    const render = (ts: number) => {
      const canvas = canvasRef.current;
      if (!canvas) {
        raf = requestAnimationFrame(render);
        return;
      }

      const dpr = window.devicePixelRatio || 1;
      const rect = canvas.getBoundingClientRect();
      const targetW = Math.max(320, Math.round(rect.width * dpr));
      const targetH = Math.max(190, Math.round(rect.height * dpr));
      if (canvas.width !== targetW || canvas.height !== targetH) {
        canvas.width = targetW;
        canvas.height = targetH;
      }

      const ctx = canvas.getContext("2d");
      if (!ctx) {
        raf = requestAnimationFrame(render);
        return;
      }

      const sim = simRef.current;
      const dt = sim.lastTs > 0 ? Math.min(0.05, (ts - sim.lastTs) / 1000) : 0.016;
      sim.lastTs = ts;

      const tick = tickRef.current;
      const activeRpm = running ? (tick?.rpm ?? rpm) : 0;
      const activeHz = running ? (tick?.hz ?? hz) : 0;
      const activeGas = running ? (tick?.gas ?? gas) : 0;
      const activeBoost = running ? (tick?.boost ?? boost) : 0;
      const activeGear = tick?.gear ?? gear;
      const activeGearMode = tick?.gearMode ?? gearMode;
      const activeFsm = running ? (tick?.fsmState ?? fsmState) : "OFF";
      const activeShift = running && (tick?.shiftFlash ?? shiftFlash);
      const bL = running ? (tick?.bankL ?? 0) : 0;
      const bR = running ? (tick?.bankR ?? 0) : 0;

      if (running && activeRpm > 0) {
        const visualRpm = Math.min(2600, activeRpm * 0.48 + (activeFsm === "CRANKING" ? 90 : 220));
        sim.crankDeg = (sim.crankDeg + visualRpm * 6 * dt) % 720;

        if (tick && tick.firingIdx !== sim.lastFiringIdx) {
          sim.lastFiringIdx = tick.firingIdx;
          const cylIdx = tick.firingIdx % Math.max(1, spec.firingDeg.length);
          sim.flashHeat[cylIdx] = 1.0;
        }
      }

      for (let i = 0; i < sim.flashHeat.length; i++) {
        sim.flashHeat[i] = Math.max(0, sim.flashHeat[i] - dt * 6.5);
      }
      const firingPulse =
        running && sim.lastFiringIdx >= 0
          ? sim.flashHeat[sim.lastFiringIdx % Math.max(1, spec.firingDeg.length)]
          : 0;
      const waveVal =
        running && activeRpm > 0
          ? Math.sin(sim.crankDeg * DEG2RAD * (spec.cylinders * 0.5)) * (0.35 + 0.65 * activeGas) +
            firingPulse * 0.45 +
            activeBoost * 0.15 * Math.sin(ts * 0.04)
          : 0;
      sim.wave[sim.waveIdx % sim.wave.length] = waveVal;
      sim.waveIdx += 1;

      const w = canvas.width;
      const h = canvas.height;
      ctx.clearRect(0, 0, w, h);
      ctx.save();
      ctx.scale(dpr, dpr);
      const cw = w / dpr;
      const ch = h / dpr;

      ctx.fillStyle = "rgba(12, 14, 18, 0.94)";
      ctx.fillRect(0, 0, cw, ch);
      ctx.strokeStyle = "rgba(255,255,255,0.05)";
      ctx.lineWidth = 1;
      for (let x = 20; x < cw; x += 24) {
        ctx.beginPath();
        ctx.moveTo(x, 0);
        ctx.lineTo(x, ch);
        ctx.stroke();
      }
      for (let y = 20; y < ch; y += 24) {
        ctx.beginPath();
        ctx.moveTo(0, y);
        ctx.lineTo(cw, y);
        ctx.stroke();
      }

      const splitX = cw * 0.58;

      if (spec.layout === "rotary") {
        drawRotary(ctx, splitX * 0.5, ch * 0.52, Math.min(splitX, ch) * 0.36, sim.crankDeg, Math.max(sim.flashHeat[0], bL), running);
      } else if (spec.layout === "inline") {
        drawInlineEngine(ctx, splitX, ch, spec, sim.crankDeg, sim.flashHeat, running);
      } else {
        drawVOrWEngine(ctx, splitX * 0.5, ch * 0.58, Math.min(splitX * 0.42, ch * 0.42), spec, sim.crankDeg, sim.flashHeat, bL, bR, running);
      }

      // Header labels on engine pane
      ctx.fillStyle = "rgba(255,255,255,0.82)";
      ctx.font = "600 11px ui-monospace, SFMono-Regular, Menlo, monospace";
      ctx.fillText(`${spec.shortName.toUpperCase()} · ${spec.layout.toUpperCase()} ${spec.cylinders}`, 12, 18);
      ctx.fillStyle = running ? "#f59e0b" : "rgba(255,255,255,0.4)";
      ctx.font = "500 10px ui-monospace, SFMono-Regular, Menlo, monospace";
      ctx.fillText(spec.intervalLabel, 12, 32);

      // FSM & Gear HUD badge at bottom-left of engine pane
      const fsmColor =
        activeFsm === "CRANKING" || activeFsm === "IGNITION"
          ? "#fbbf24"
          : activeFsm === "STOPPING"
            ? "#f87171"
            : activeFsm === "PULL" || activeFsm === "CATCH"
              ? "#fb923c"
              : running
                ? "#34d399"
                : "rgba(255,255,255,0.45)";
      ctx.fillStyle = fsmColor;
      ctx.font = "700 10px ui-monospace, SFMono-Regular, Menlo, monospace";
      ctx.fillText(`FSM:${activeFsm}`, 12, ch - 12);

      const gearText = `G${activeGear} [${activeGearMode.toUpperCase()}]`;
      ctx.fillStyle = activeShift ? "#f97316" : "rgba(255,255,255,0.75)";
      ctx.fillText(activeShift ? `${gearText} SHIFT!` : gearText, 112, ch - 12);

      if (activeBoost > 0.02) {
        ctx.fillStyle = "#38bdf8";
        ctx.fillText(`BOOST ${Math.round(activeBoost * 100)}%`, 228, ch - 12);
      }

      // Divider
      ctx.strokeStyle = "rgba(255,255,255,0.1)";
      ctx.beginPath();
      ctx.moveTo(splitX, 10);
      ctx.lineTo(splitX, ch - 10);
      ctx.stroke();

      // Right Panel: 720° Firing Phase Wheel + Waveform
      const wheelCx = splitX + (cw - splitX) * 0.5;
      const wheelCy = ch * 0.42;
      const wheelR = Math.min((cw - splitX) * 0.34, ch * 0.28);

      drawPhaseWheel(ctx, wheelCx, wheelCy, wheelR, spec, sim.crankDeg, sim.flashHeat, running);

      const scopeX = splitX + 12;
      const scopeY = ch - 34;
      const scopeW = cw - splitX - 24;
      ctx.strokeStyle = activeShift ? "#f97316" : running ? "#34d399" : "rgba(255,255,255,0.2)";
      ctx.lineWidth = 1.6;
      ctx.beginPath();
      for (let i = 0; i < sim.wave.length; i++) {
        const idx = (sim.waveIdx + i) % sim.wave.length;
        const px = scopeX + (i / (sim.wave.length - 1)) * scopeW;
        const py = scopeY - sim.wave[idx] * 14;
        if (i === 0) ctx.moveTo(px, py);
        else ctx.lineTo(px, py);
      }
      ctx.stroke();

      ctx.fillStyle = "rgba(255,255,255,0.55)";
      ctx.font = "500 10px ui-monospace, SFMono-Regular, Menlo, monospace";
      ctx.fillText(running ? `${Math.round(activeRpm)} RPM · ${Math.round(activeHz)} Hz` : "IDLE STANDBY", splitX + 12, 18);

      ctx.restore();
      raf = requestAnimationFrame(render);
    };

    raf = requestAnimationFrame(render);
    return () => cancelAnimationFrame(raf);
  }, [spec, running, rpm, hz, gas, boost, gear, gearMode, fsmState, shiftFlash, tickRef]);

  return (
    <canvas
      ref={canvasRef}
      className="h-56 w-full rounded-lg border border-border/80 bg-zinc-950 sm:h-64"
      aria-label={`Live synchronized animation for ${spec.name}`}
    />
  );
}

function drawInlineEngine(
  ctx: CanvasRenderingContext2D,
  width: number,
  height: number,
  spec: EngineSpec,
  crankDeg: number,
  flashHeat: Float32Array,
  running: boolean,
) {
  const n = spec.cylinders;
  const spacing = Math.min(48, (width - 52) / n);
  const startX = width * 0.5 - ((n - 1) * spacing) / 2;
  const crankY = height * 0.75;
  const crankR = 14;
  const rodLen = 52;
  const pistonW = Math.min(26, spacing * 0.68);
  const pistonH = 18;
  const topY = crankY - rodLen - crankR - 22;

  for (let i = 0; i < n; i++) {
    const cx = startX + i * spacing;
    const phase = (crankDeg - spec.firingDeg[i % spec.firingDeg.length]) * DEG2RAD;
    const pinX = cx + Math.sin(phase) * crankR;
    const pinY = crankY - Math.cos(phase) * crankR;
    const pistonY = pinY - Math.sqrt(Math.max(100, rodLen * rodLen - Math.pow(pinX - cx, 2)));

    ctx.fillStyle = "rgba(255,255,255,0.04)";
    ctx.strokeStyle = "rgba(255,255,255,0.22)";
    ctx.lineWidth = 1.2;
    ctx.fillRect(cx - pistonW / 2 - 2, topY, pistonW + 4, crankY - topY - 12);
    ctx.strokeRect(cx - pistonW / 2 - 2, topY, pistonW + 4, crankY - topY - 12);

    const heat = running ? flashHeat[i] : 0;
    if (heat > 0.04) {
      const grad = ctx.createRadialGradient(cx, topY + 8, 1, cx, topY + 14, pistonW);
      grad.addColorStop(0, `rgba(255, 235, 160, ${heat})`);
      grad.addColorStop(0.5, `rgba(249, 115, 22, ${heat * 0.85})`);
      grad.addColorStop(1, "rgba(249, 115, 22, 0)");
      ctx.fillStyle = grad;
      ctx.fillRect(cx - pistonW / 2 - 1, topY + 1, pistonW + 2, Math.max(8, pistonY - topY));
    }

    ctx.strokeStyle = "#94a3b8";
    ctx.lineWidth = 3;
    ctx.beginPath();
    ctx.moveTo(cx, pistonY + pistonH * 0.5);
    ctx.lineTo(pinX, pinY);
    ctx.stroke();

    ctx.strokeStyle = "#64748b";
    ctx.lineWidth = 2.2;
    ctx.beginPath();
    ctx.moveTo(cx, crankY);
    ctx.lineTo(pinX, pinY);
    ctx.stroke();

    ctx.fillStyle = heat > 0.25 ? "#fb923c" : "#e2e8f0";
    ctx.fillRect(cx - pistonW / 2, pistonY, pistonW, pistonH);

    ctx.fillStyle = "#f59e0b";
    ctx.beginPath();
    ctx.arc(pinX, pinY, 3, 0, Math.PI * 2);
    ctx.fill();
  }

  ctx.strokeStyle = "rgba(255,255,255,0.28)";
  ctx.lineWidth = 2;
  ctx.beginPath();
  ctx.moveTo(startX - 18, crankY);
  ctx.lineTo(startX + (n - 1) * spacing + 18, crankY);
  ctx.stroke();
}

function drawVOrWEngine(
  ctx: CanvasRenderingContext2D,
  cx: number,
  cy: number,
  scale: number,
  spec: EngineSpec,
  crankDeg: number,
  flashHeat: Float32Array,
  bankL: number,
  bankR: number,
  running: boolean,
) {
  const crankR = scale * 0.24;
  const rodLen = scale * 0.72;
  const pistonW = 22;
  const pistonH = 14;

  const bankAngles: number[] =
    spec.layout === "boxer"
      ? [-Math.PI / 2, Math.PI / 2]
      : spec.layout === "w"
        ? [
            -(spec.bankAngleDeg * 0.5 + 7.5) * DEG2RAD,
            -(spec.bankAngleDeg * 0.5 - 7.5) * DEG2RAD,
            (spec.bankAngleDeg * 0.5 - 7.5) * DEG2RAD,
            (spec.bankAngleDeg * 0.5 + 7.5) * DEG2RAD,
          ]
        : [-(spec.bankAngleDeg * 0.5) * DEG2RAD, (spec.bankAngleDeg * 0.5) * DEG2RAD];

  const banksCount = bankAngles.length;
  const cylsPerBank = Math.max(1, Math.round(spec.cylinders / banksCount));

  ctx.strokeStyle = "rgba(255,255,255,0.16)";
  ctx.lineWidth = 2;
  ctx.beginPath();
  ctx.arc(cx, cy, crankR + 10, 0, Math.PI * 2);
  ctx.stroke();

  for (let b = 0; b < banksCount; b++) {
    const angle = bankAngles[b];
    const ux = Math.sin(angle);
    const uy = -Math.cos(angle);
    const px = Math.cos(angle);
    const py = Math.sin(angle);
    const bankGlow = b % 2 === 0 ? bankL : bankR;

    const boreLen = crankR + rodLen + 26;
    ctx.save();
    ctx.translate(cx, cy);
    ctx.rotate(angle);
    ctx.fillStyle = running && bankGlow > 0.08 ? `rgba(249, 115, 22, ${bankGlow * 0.14})` : "rgba(255,255,255,0.04)";
    ctx.strokeStyle = running && bankGlow > 0.3 ? "rgba(249, 115, 22, 0.5)" : "rgba(255,255,255,0.22)";
    ctx.lineWidth = 1.3;
    ctx.fillRect(-pistonW / 2 - 2, -boreLen, pistonW + 4, boreLen - crankR * 0.5);
    ctx.strokeRect(-pistonW / 2 - 2, -boreLen, pistonW + 4, boreLen - crankR * 0.5);
    ctx.restore();

    for (let k = cylsPerBank - 1; k >= 0; k--) {
      const cylIdx = (b + k * banksCount) % spec.firingDeg.length;
      const depthAlpha = k === 0 ? 1.0 : 0.38;
      const theta = (crankDeg - spec.firingDeg[cylIdx]) * DEG2RAD - angle;
      const pinX = cx + Math.sin(theta + angle) * crankR;
      const pinY = cy - Math.cos(theta + angle) * crankR;

      const relX = pinX - cx;
      const relY = pinY - cy;
      const along = relX * ux + relY * uy;
      const perp = relX * px + relY * py;
      const reach = along + Math.sqrt(Math.max(40, rodLen * rodLen - perp * perp));

      const pistX = cx + ux * reach;
      const pistY = cy + uy * reach;

      const heat = running ? Math.max(flashHeat[cylIdx], bankGlow * 0.35) : 0;
      if (heat > 0.05) {
        ctx.save();
        ctx.translate(cx, cy);
        ctx.rotate(angle);
        const grad = ctx.createRadialGradient(0, -boreLen + 8, 1, 0, -boreLen + 14, pistonW);
        grad.addColorStop(0, `rgba(255, 240, 170, ${heat * depthAlpha})`);
        grad.addColorStop(0.55, `rgba(249, 115, 22, ${heat * 0.8 * depthAlpha})`);
        grad.addColorStop(1, "rgba(249, 115, 22, 0)");
        ctx.fillStyle = grad;
        ctx.fillRect(-pistonW / 2, -boreLen + 1, pistonW, Math.max(8, boreLen - reach - 4));
        ctx.restore();
      }

      ctx.strokeStyle = `rgba(148, 163, 184, ${depthAlpha})`;
      ctx.lineWidth = k === 0 ? 3 : 1.6;
      ctx.beginPath();
      ctx.moveTo(pistX, pistY);
      ctx.lineTo(pinX, pinY);
      ctx.stroke();

      ctx.save();
      ctx.translate(pistX, pistY);
      ctx.rotate(angle);
      ctx.fillStyle = heat > 0.25 ? `rgba(251, 146, 60, ${depthAlpha})` : `rgba(226, 232, 240, ${depthAlpha})`;
      ctx.fillRect(-pistonW / 2, -pistonH / 2, pistonW, pistonH);
      ctx.restore();

      if (k === 0) {
        ctx.strokeStyle = "#64748b";
        ctx.lineWidth = 2.5;
        ctx.beginPath();
        ctx.moveTo(cx, cy);
        ctx.lineTo(pinX, pinY);
        ctx.stroke();

        ctx.fillStyle = "#f59e0b";
        ctx.beginPath();
        ctx.arc(pinX, pinY, 3.5, 0, Math.PI * 2);
        ctx.fill();
      }
    }
  }

  ctx.fillStyle = "#e2e8f0";
  ctx.beginPath();
  ctx.arc(cx, cy, 4.5, 0, Math.PI * 2);
  ctx.fill();
}

function drawRotary(
  ctx: CanvasRenderingContext2D,
  cx: number,
  cy: number,
  r: number,
  crankDeg: number,
  heat: number,
  running: boolean,
) {
  ctx.strokeStyle = "rgba(255,255,255,0.28)";
  ctx.fillStyle = "rgba(255,255,255,0.04)";
  ctx.lineWidth = 2;
  ctx.beginPath();
  const e = r * 0.16;
  const R = r * 0.78;
  for (let a = 0; a <= 360; a += 4) {
    const rad = a * DEG2RAD;
    const x = cx + R * Math.cos(rad) + e * Math.cos(3 * rad);
    const y = cy + R * Math.sin(rad) + e * Math.sin(3 * rad);
    if (a === 0) ctx.moveTo(x, y);
    else ctx.lineTo(x, y);
  }
  ctx.closePath();
  ctx.fill();
  ctx.stroke();

  if (running && heat > 0.04) {
    const grad = ctx.createRadialGradient(cx + R * 0.72, cy, 2, cx + R * 0.72, cy, r * 0.55);
    grad.addColorStop(0, `rgba(255, 240, 170, ${heat})`);
    grad.addColorStop(0.5, `rgba(249, 115, 22, ${heat * 0.8})`);
    grad.addColorStop(1, "rgba(249, 115, 22, 0)");
    ctx.fillStyle = grad;
    ctx.beginPath();
    ctx.arc(cx + R * 0.72, cy, r * 0.55, 0, Math.PI * 2);
    ctx.fill();
  }

  const eccAngle = crankDeg * DEG2RAD;
  const rcx = cx + Math.cos(eccAngle) * (e * 0.8);
  const rcy = cy + Math.sin(eccAngle) * (e * 0.8);
  const rotorAngle = (crankDeg / 3) * DEG2RAD;

  ctx.save();
  ctx.translate(rcx, rcy);
  ctx.rotate(rotorAngle);
  ctx.fillStyle = "rgba(226, 232, 240, 0.22)";
  ctx.strokeStyle = "#e2e8f0";
  ctx.lineWidth = 2;
  ctx.beginPath();
  const apexR = R * 0.88;
  for (let i = 0; i < 3; i++) {
    const a1 = i * 120 * DEG2RAD;
    const a2 = (i + 1) * 120 * DEG2RAD;
    const mid = (i + 0.5) * 120 * DEG2RAD;
    const x1 = Math.cos(a1) * apexR;
    const y1 = Math.sin(a1) * apexR;
    const x2 = Math.cos(a2) * apexR;
    const y2 = Math.sin(a2) * apexR;
    const ctrlX = Math.cos(mid) * (apexR * 0.72);
    const ctrlY = Math.sin(mid) * (apexR * 0.72);
    if (i === 0) ctx.moveTo(x1, y1);
    ctx.quadraticCurveTo(ctrlX, ctrlY, x2, y2);
  }
  ctx.closePath();
  ctx.fill();
  ctx.stroke();
  ctx.restore();

  ctx.fillStyle = "#f59e0b";
  ctx.beginPath();
  ctx.arc(cx, cy, 4, 0, Math.PI * 2);
  ctx.fill();
}

function drawPhaseWheel(
  ctx: CanvasRenderingContext2D,
  cx: number,
  cy: number,
  r: number,
  spec: EngineSpec,
  crankDeg: number,
  flashHeat: Float32Array,
  running: boolean,
) {
  ctx.strokeStyle = "rgba(255,255,255,0.16)";
  ctx.lineWidth = 2;
  ctx.beginPath();
  ctx.arc(cx, cy, r, 0, Math.PI * 2);
  ctx.stroke();

  spec.firingDeg.forEach((deg, idx) => {
    const rad = (deg / 720) * Math.PI * 2 - Math.PI / 2;
    const heat = running ? flashHeat[idx] : 0;
    const inner = r - 6;
    const outer = r + 6 + heat * 6;
    ctx.strokeStyle = heat > 0.15 ? "#f97316" : "rgba(245, 158, 11, 0.55)";
    ctx.lineWidth = heat > 0.15 ? 3 : 1.6;
    ctx.beginPath();
    ctx.moveTo(cx + Math.cos(rad) * inner, cy + Math.sin(rad) * inner);
    ctx.lineTo(cx + Math.cos(rad) * outer, cy + Math.sin(rad) * outer);
    ctx.stroke();
  });

  const needleRad = (crankDeg / 720) * Math.PI * 2 - Math.PI / 2;
  ctx.strokeStyle = running ? "#34d399" : "rgba(255,255,255,0.35)";
  ctx.lineWidth = 2.2;
  ctx.beginPath();
  ctx.moveTo(cx, cy);
  ctx.lineTo(cx + Math.cos(needleRad) * (r - 2), cy + Math.sin(needleRad) * (r - 2));
  ctx.stroke();

  ctx.fillStyle = running ? "#34d399" : "rgba(255,255,255,0.45)";
  ctx.beginPath();
  ctx.arc(cx, cy, 3.5, 0, Math.PI * 2);
  ctx.fill();

  ctx.fillStyle = "rgba(255,255,255,0.5)";
  ctx.font = "500 9px ui-monospace, SFMono-Regular, Menlo, monospace";
  ctx.textAlign = "center";
  ctx.fillText("720° FIRING PHASE", cx, cy + r + 16);
  ctx.textAlign = "left";
}
