import { useEffect, useReducer } from "react";
import {
  DEFAULT_CONFIG, S_DONE, S_IDLE, cMatrix, createSim2, lcg, randomMatrix, referenceMatmul, step2, traceRow2, validateConfig, validateMatrices,
  view2, zeroMatrix, dataMax, dataMin,
  type ArrayConfig, type Matrix, type Sim2, type TraceRow2,
} from "../engine2";

export type Preset = "random" | "identity" | "zero" | "extreme" | "ones";

interface State {
  cfg: ArrayConfig; A: Matrix; B: Matrix; history: Sim2[]; idx: number; playing: boolean; speedMs: number; seed: number; sel: number;
}
type Action =
  | { type: "next" } | { type: "tick" } | { type: "prev" } | { type: "reset" } | { type: "start" } | { type: "pause" } | { type: "resume" } | { type: "runAll" }
  | { type: "cfg"; patch: Partial<ArrayConfig> } | { type: "setA"; A: Matrix } | { type: "setB"; B: Matrix }
  | { type: "preset"; p: Preset } | { type: "speed"; ms: number } | { type: "select"; pe: number };

export function makeMatrices(cfg: ArrayConfig, p: Preset, seed: number): { A: Matrix; B: Matrix } {
  const rnd = lcg(seed);
  const hi = dataMax(cfg.dataW), lo = dataMin(cfg.dataW);
  switch (p) {
    case "identity": {
      const A = zeroMatrix(cfg.M, cfg.K).map((r, i) => r.map((_, k) => (i === k ? 1 : 0)));
      return { A, B: randomMatrix(cfg.K, cfg.N, Math.min(cfg.dataW, 5), rnd) };
    }
    case "zero": return { A: zeroMatrix(cfg.M, cfg.K), B: randomMatrix(cfg.K, cfg.N, cfg.dataW, rnd) };
    case "ones": return { A: zeroMatrix(cfg.M, cfg.K).map((r) => r.map(() => 1)), B: zeroMatrix(cfg.K, cfg.N).map((r) => r.map(() => 1)) };
    case "extreme": return { A: zeroMatrix(cfg.M, cfg.K).map((r) => r.map(() => lo)), B: zeroMatrix(cfg.K, cfg.N).map((r) => r.map(() => lo)) };
    default: return { A: randomMatrix(cfg.M, cfg.K, Math.min(cfg.dataW, 6), rnd), B: randomMatrix(cfg.K, cfg.N, Math.min(cfg.dataW, 6), rnd) };
  }
  void hi;
}

const fresh = (cfg: ArrayConfig): Sim2[] => [createSim2(cfg)];

function advance(s: State): State {
  const err = validateConfig(s.cfg) ?? validateMatrices(s.cfg, s.A, s.B);
  if (s.idx < s.history.length - 1) return { ...s, idx: s.idx + 1 };
  const cur = s.history[s.idx];
  if (s.history.length === 1) {
    if (err) return { ...s, playing: false };
    return { ...s, history: [...s.history, step2(cur, true, { A: s.A, B: s.B })], idx: s.idx + 1 };
  }
  if (cur.state === S_IDLE) return { ...s, playing: false };
  return { ...s, history: [...s.history, step2(cur)], idx: s.idx + 1 };
}

function reducer(s: State, a: Action): State {
  switch (a.type) {
    case "next": return advance(s);
    case "tick": {
      if (s.history[s.idx].state === S_DONE && s.idx === s.history.length - 1) return { ...s, playing: false };
      const n = advance(s);
      return n.history[n.idx].state === S_DONE ? { ...n, playing: false } : n;
    }
    case "prev": return { ...s, idx: Math.max(0, s.idx - 1), playing: false };
    case "reset": return { ...s, history: fresh(s.cfg), idx: 0, playing: false };
    case "start": return { ...s, history: fresh(s.cfg), idx: 0, playing: true };
    case "pause": return { ...s, playing: false };
    case "resume": return { ...s, playing: true };
    case "runAll": {
      let n: State = s.history.length === 1 ? advance(s) : { ...s, idx: s.history.length - 1 };
      for (let g = 0; g < 4000 && n.history[n.idx].state !== S_DONE && n.history[n.idx].state !== S_IDLE; g++) n = advance(n);
      return { ...n, playing: false };
    }
    case "cfg": {
      const cfg = { ...s.cfg, ...a.patch };
      const dimsChanged = cfg.M !== s.cfg.M || cfg.N !== s.cfg.N || cfg.K !== s.cfg.K || cfg.dataW !== s.cfg.dataW;
      let { A, B } = s;
      if (dimsChanged) ({ A, B } = makeMatrices(cfg, "random", s.seed));
      return { ...s, cfg, A, B, history: fresh(cfg), idx: 0, playing: false, sel: 0 };
    }
    case "setA": return { ...s, A: a.A, history: fresh(s.cfg), idx: 0, playing: false };
    case "setB": return { ...s, B: a.B, history: fresh(s.cfg), idx: 0, playing: false };
    case "preset": {
      const seed = s.seed + 1;
      const m = makeMatrices(s.cfg, a.p, seed);
      return { ...s, ...m, seed, history: fresh(s.cfg), idx: 0, playing: false };
    }
    case "speed": return { ...s, speedMs: a.ms };
    case "select": return { ...s, sel: a.pe };
  }
}

export function useP2() {
  const [s, dispatch] = useReducer(reducer, undefined, (): State => {
    const cfg = DEFAULT_CONFIG;
    const { A, B } = makeMatrices(cfg, "random", 1);
    return { cfg, A, B, history: fresh(cfg), idx: 0, playing: false, speedMs: 450, seed: 1, sel: 0 };
  });
  useEffect(() => {
    if (!s.playing) return;
    const id = setInterval(() => dispatch({ type: "tick" }), s.speedMs);
    return () => clearInterval(id);
  }, [s.playing, s.speedMs]);

  const cfgError = validateConfig(s.cfg);
  const inputError = cfgError ?? validateMatrices(s.cfg, s.A, s.B);
  const sim = s.history[s.idx];
  const cv = view2(sim);
  const rows: TraceRow2[] = s.history.slice(0, s.idx + 1).filter((x) => x.state !== S_IDLE).map(traceRow2);
  const ref = cfgError ? null : referenceMatmul(s.A, s.B);
  const hwC = sim.got.every(Boolean) ? cMatrix(sim) : null;
  return { ...s, sim, view: cv, rows, ref, hwC, inputError, cfgError, canPrev: s.idx > 0, started: s.history.length > 1, dispatch };
}
export type P2Ctx = ReturnType<typeof useP2>;
