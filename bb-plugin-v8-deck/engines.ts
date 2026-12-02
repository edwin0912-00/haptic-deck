export type EngineLayout = "inline" | "v" | "boxer" | "w" | "rotary";

export type EngineCategory = "4-5 cyl" | "6 cyl & Rotary" | "V8 & W8" | "V10" | "V12 & W12";

export interface EngineSpec {
  id: string;
  name: string;
  shortName: string;
  category: EngineCategory;
  cylinders: number;
  layout: EngineLayout;
  bankAngleDeg: number;
  firingDeg: number[];
  intervalLabel: string;
  defaultIdleHz: number;
  maxRpm: number;
  pitchScale: number;
  specNote: string;
}

export const ENGINE_SPECS: EngineSpec[] = [
  {
    id: "muscle-v8",
    name: "Old Muscle V8 (Cross-Plane)",
    shortName: "Muscle V8",
    category: "V8 & W8",
    cylinders: 8,
    layout: "v",
    bankAngleDeg: 90,
    firingDeg: [0, 90, 180, 270, 360, 450, 540, 630],
    intervalLabel: "90° Cross-Plane Lope",
    defaultIdleHz: 54,
    maxRpm: 5800,
    pitchScale: 1.0,
    specNote: "90° V8 · кулачкове «буль-буль»",
  },
  {
    id: "bmw-b48",
    name: "BMW X3 30i (B48 2.0T)",
    shortName: "BMW X3 B48",
    category: "4-5 cyl",
    cylinders: 4,
    layout: "inline",
    bankAngleDeg: 0,
    firingDeg: [0, 180, 360, 540],
    intervalLabel: "180° Even I4 · TwinScroll",
    defaultIdleHz: 60,
    maxRpm: 6800,
    pitchScale: 1.15,
    specNote: "B48B20 · 4 цил · ~258–270 к.с.",
  },
  {
    id: "v4-90",
    name: "V4 90° (Ducati / Fulvia)",
    shortName: "V4 90°",
    category: "4-5 cyl",
    cylinders: 4,
    layout: "v",
    bankAngleDeg: 90,
    firingDeg: [0, 180, 270, 450],
    intervalLabel: "180° / 90° / 180° / 270° Odd",
    defaultIdleHz: 62,
    maxRpm: 7800,
    pitchScale: 1.12,
    specNote: "90° V4 · нерівномірний спалах",
  },
  {
    id: "boxer-h4",
    name: "Subaru Boxer H4 (EJ25)",
    shortName: "Boxer H4",
    category: "4-5 cyl",
    cylinders: 4,
    layout: "boxer",
    bankAngleDeg: 180,
    firingDeg: [0, 180, 360, 540],
    intervalLabel: "180° Boxer · UEL Rumble",
    defaultIdleHz: 54,
    maxRpm: 7000,
    pitchScale: 0.96,
    specNote: "180° опозитник · нерівна випускна",
  },
  {
    id: "audi-i5",
    name: "Audi 2.5 TFSI (Inline-5)",
    shortName: "Audi I5",
    category: "4-5 cyl",
    cylinders: 5,
    layout: "inline",
    bankAngleDeg: 0,
    firingDeg: [0, 144, 288, 432, 576],
    intervalLabel: "144° Even I5 (2.5-Order)",
    defaultIdleHz: 60,
    maxRpm: 7400,
    pitchScale: 1.22,
    specNote: "1-2-4-5-3 · фірмовий рик 5 цил",
  },
  {
    id: "vw-vr5",
    name: "VW VR5 (15° Staggered V5)",
    shortName: "VW VR5",
    category: "4-5 cyl",
    cylinders: 5,
    layout: "v",
    bankAngleDeg: 15,
    firingDeg: [0, 129, 288, 417, 576],
    intervalLabel: "129° / 159° VR5 Stagger",
    defaultIdleHz: 56,
    maxRpm: 6600,
    pitchScale: 1.12,
    specNote: "15° вузький розвал · VR5",
  },
  {
    id: "v6-60",
    name: "V6 60° (Nissan VQ / Busso)",
    shortName: "V6 60°",
    category: "6 cyl & Rotary",
    cylinders: 6,
    layout: "v",
    bankAngleDeg: 60,
    firingDeg: [0, 120, 240, 360, 480, 600],
    intervalLabel: "120° Even V6",
    defaultIdleHz: 58,
    maxRpm: 7400,
    pitchScale: 1.2,
    specNote: "60° V6 · чистий трубний тембр",
  },
  {
    id: "v6-90-odd",
    name: "V6 90° Odd-Fire (PRV)",
    shortName: "V6 Odd",
    category: "6 cyl & Rotary",
    cylinders: 6,
    layout: "v",
    bankAngleDeg: 90,
    firingDeg: [0, 90, 240, 330, 480, 570],
    intervalLabel: "90° / 150° Odd-Fire V6",
    defaultIdleHz: 54,
    maxRpm: 6400,
    pitchScale: 1.04,
    specNote: "90° V6 · асиметричний такт",
  },
  {
    id: "bmw-i6",
    name: "BMW B58 / 2JZ-GTE (Inline-6)",
    shortName: "I6 B58/2JZ",
    category: "6 cyl & Rotary",
    cylinders: 6,
    layout: "inline",
    bankAngleDeg: 0,
    firingDeg: [0, 120, 240, 360, 480, 600],
    intervalLabel: "120° Balanced I6",
    defaultIdleHz: 56,
    maxRpm: 7500,
    pitchScale: 1.26,
    specNote: "Рядна шістка · ідеальний баланс",
  },
  {
    id: "rotary-13b",
    name: "Mazda 13B Rotary (Bridgeport)",
    shortName: "Rotary 13B",
    category: "6 cyl & Rotary",
    cylinders: 3,
    layout: "rotary",
    bankAngleDeg: 0,
    firingDeg: [0, 120, 240],
    intervalLabel: "120° Rotor · Brap-Brap",
    defaultIdleHz: 68,
    maxRpm: 9000,
    pitchScale: 1.48,
    specNote: "Ванкель · роторні «брап-брап»",
  },
  {
    id: "audi-a8-v8",
    name: "Audi A8 V8 (4.0 TFSI)",
    shortName: "Audi A8 V8",
    category: "V8 & W8",
    cylinders: 8,
    layout: "v",
    bankAngleDeg: 90,
    firingDeg: [0, 90, 180, 270, 360, 450, 540, 630],
    intervalLabel: "90° Cross-Plane BiTurbo",
    defaultIdleHz: 52,
    maxRpm: 6500,
    pitchScale: 1.02,
    specNote: "90° V8 BiTurbo · стриманий бас",
  },
  {
    id: "flat-v8",
    name: "Flat-Plane V8 (Ferrari 458)",
    shortName: "Flat-Plane V8",
    category: "V8 & W8",
    cylinders: 8,
    layout: "v",
    bankAngleDeg: 90,
    firingDeg: [0, 90, 180, 270, 360, 450, 540, 630],
    intervalLabel: "90° Flat-Plane 180° Crank",
    defaultIdleHz: 66,
    maxRpm: 8800,
    pitchScale: 1.38,
    specNote: "Плоский колінвал · високий віск",
  },
  {
    id: "vw-w8",
    name: "VW Passat W8 (4.0L W8)",
    shortName: "Passat W8",
    category: "V8 & W8",
    cylinders: 8,
    layout: "w",
    bankAngleDeg: 72,
    firingDeg: [0, 75, 180, 255, 360, 435, 540, 615],
    intervalLabel: "75° / 105° W8 Stagger",
    defaultIdleHz: 58,
    maxRpm: 6800,
    pitchScale: 1.15,
    specNote: "Два VR4 під 72° · рідкісний W8",
  },
  {
    id: "gallardo-1",
    name: "Lamborghini Gallardo 1 (5.0L Even)",
    shortName: "Gallardo 5.0",
    category: "V10",
    cylinders: 10,
    layout: "v",
    bankAngleDeg: 90,
    firingDeg: [0, 72, 144, 216, 288, 360, 432, 504, 576, 648],
    intervalLabel: "72° Even-Fire (18° Split-Pin)",
    defaultIdleHz: 66,
    maxRpm: 8400,
    pitchScale: 1.44,
    specNote: "2003–2008 · рівні 72° · F1 виск",
  },
  {
    id: "gallardo-2",
    name: "Lamborghini Gallardo 2 LP560 (5.2L Odd)",
    shortName: "Gallardo 5.2",
    category: "V10",
    cylinders: 10,
    layout: "v",
    bankAngleDeg: 90,
    firingDeg: [0, 54, 144, 198, 288, 342, 432, 486, 576, 630],
    intervalLabel: "54° / 90° Odd-Fire (Shared Pin)",
    defaultIdleHz: 62,
    maxRpm: 8600,
    pitchScale: 1.36,
    specNote: "2008+ LP560 · не в такт 54°/90°",
  },
  {
    id: "audi-s8-v10",
    name: "Audi S8 V10 (5.2 FSI Odd)",
    shortName: "Audi S8 V10",
    category: "V10",
    cylinders: 10,
    layout: "v",
    bankAngleDeg: 90,
    firingDeg: [0, 54, 144, 198, 288, 342, 432, 486, 576, 630],
    intervalLabel: "54° / 90° Odd-Fire V10",
    defaultIdleHz: 58,
    maxRpm: 7200,
    pitchScale: 1.18,
    specNote: "5.2 FSI · глибший баритон 54°/90°",
  },
  {
    id: "viper-v10",
    name: "Dodge Viper V10 (8.4L Odd)",
    shortName: "Viper V10",
    category: "V10",
    cylinders: 10,
    layout: "v",
    bankAngleDeg: 90,
    firingDeg: [0, 54, 144, 198, 288, 342, 432, 486, 576, 630],
    intervalLabel: "54° / 90° Odd-Fire 8.4L",
    defaultIdleHz: 48,
    maxRpm: 6200,
    pitchScale: 0.84,
    specNote: "8.4L OHV · брутальний 54°/90°",
  },
  {
    id: "audi-a8-w12",
    name: "Audi A8 W12 (6.3 FSI)",
    shortName: "Audi A8 W12",
    category: "V12 & W12",
    cylinders: 12,
    layout: "w",
    bankAngleDeg: 72,
    firingDeg: [0, 52.5, 120, 172.5, 240, 292.5, 360, 412.5, 480, 532.5, 600, 652.5],
    intervalLabel: "52.5° / 67.5° W12 Turbine",
    defaultIdleHz: 56,
    maxRpm: 6800,
    pitchScale: 1.24,
    specNote: "Два VR6 під 72° · оксамитова тяга",
  },
  {
    id: "v12-60",
    name: "60° V12 (Lambo / Ferrari)",
    shortName: "V12 60°",
    category: "V12 & W12",
    cylinders: 12,
    layout: "v",
    bankAngleDeg: 60,
    firingDeg: [0, 60, 120, 180, 240, 300, 360, 420, 480, 540, 600, 660],
    intervalLabel: "60° Even-Fire V12",
    defaultIdleHz: 68,
    maxRpm: 8800,
    pitchScale: 1.56,
    specNote: "60° V12 · чистий крик суперкара",
  },
];

export const ENGINE_MAP = new Map(ENGINE_SPECS.map((spec) => [spec.id, spec]));

export type EngineFSMState =
  | "OFF"
  | "CRANKING"
  | "IGNITION"
  | "CATCH"
  | "WARMUP"
  | "IDLE"
  | "CRUISE"
  | "PULL"
  | "STOPPING";

export type GearMode = "auto" | "manual";

export type MixerBandId =
  | "tick"
  | "fundamental"
  | "h2"
  | "h3"
  | "turbo"
  | "overrun"
  | "master";

export interface MixerBandMeta {
  id: MixerBandId;
  label: string;
  hint: string;
}

export const MIXER_BANDS: MixerBandMeta[] = [
  { id: "tick", label: "Тік", hint: "Firing transient & cooling ticks" },
  { id: "fundamental", label: "База", hint: "Primary crank order" },
  { id: "h2", label: "H2", hint: "2nd harmonic warmth" },
  { id: "h3", label: "H3", hint: "3rd harmonic bark" },
  { id: "turbo", label: "Турбо", hint: "Boost spool whistle" },
  { id: "overrun", label: "Відстріли", hint: "Lift-off pops & shift cut" },
  { id: "master", label: "Master", hint: "Global output ceiling" },
];

export type MixerConfig = Record<MixerBandId, { gain: number; muted: boolean }>;

export function createDefaultMixer(): MixerConfig {
  return {
    tick: { gain: 1.0, muted: false },
    fundamental: { gain: 1.0, muted: false },
    h2: { gain: 1.0, muted: false },
    h3: { gain: 1.0, muted: false },
    turbo: { gain: 1.0, muted: false },
    overrun: { gain: 1.0, muted: false },
    master: { gain: 1.0, muted: false },
  };
}

export type CompanionCharacter = "eve" | "walle" | "duo";
export type CompanionAction = "greet" | "giggle" | "crunch" | "scan" | "stop";
export type SignalKind = "build-ok" | "build-fail" | "needs-input" | "tick";
