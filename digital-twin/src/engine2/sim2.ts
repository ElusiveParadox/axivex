/**
 * Cycle-accurate behavioural model of rtl/phase2/axivex2_engine.v (any M, N, K, DATA_W, ACC_W, PIPE).
 * One step2() call = one rising clock edge. No React imports.
 *
 *   step2() PE update        axivex2_pe.v   (no result register: result == acc)
 *   lanesComb()/q            axivex2_sched.v (PIPE=1 registers the lane outputs)
 *   step2() tracker          axivex2_engine.v `got` bits / result_error
 *   step2() controller       array_controller.v (reused unchanged from Phase I)
 */
import {
  type ArrayConfig, type Matrix, cntWidth, lastCycle, referenceMatmul, wrapSigned, zeroMatrix,
} from "./config";

export const S_IDLE = 0, S_CLEAR = 1, S_RUN = 2, S_RETIRE = 3, S_DONE = 4;
export const STATE_NAMES = ["IDLE", "CLEAR", "RUN", "RETIRE", "DONE"] as const;

export interface PE2 {
  aOut: number; bOut: number;
  aValidOut: boolean; bValidOut: boolean; aLastOut: boolean; bLastOut: boolean;
  acc: number; resultValid: boolean;
}
export interface Lane { data: number; valid: boolean; last: boolean }
export interface PEIn {
  aIn: number; bIn: number; aValid: boolean; bValid: boolean; aLast: boolean; bLast: boolean; product: number;
}

export interface Sim2 {
  cfg: ArrayConfig;
  state: number;
  cycleCount: number;
  /** cycle index since the launch cycle (launch = 0, CLEAR = 1, ...) */
  cycle: number;
  aMat: Matrix;
  bMat: Matrix;
  pes: PE2[];
  got: boolean[];
  resultError: boolean;
  /** registered scheduler lanes (used only when cfg.pipe = 1) */
  q: { rows: Lane[]; cols: Lane[] };
}

const zeroPE = (): PE2 => ({
  aOut: 0, bOut: 0, aValidOut: false, bValidOut: false, aLastOut: false, bLastOut: false, acc: 0, resultValid: false,
});
const zeroLane = (): Lane => ({ data: 0, valid: false, last: false });

export function createSim2(cfg: ArrayConfig): Sim2 {
  const mn = cfg.M * cfg.N;
  return {
    cfg, state: S_IDLE, cycleCount: 0, cycle: 0,
    aMat: zeroMatrix(cfg.M, cfg.K), bMat: zeroMatrix(cfg.K, cfg.N),
    pes: Array.from({ length: mn }, zeroPE),
    got: Array<boolean>(mn).fill(false), resultError: false,
    q: { rows: Array.from({ length: cfg.M }, zeroLane), cols: Array.from({ length: cfg.N }, zeroLane) },
  };
}

export const isBusy2 = (s: Sim2): boolean => s.state === S_CLEAR || s.state === S_RUN || s.state === S_RETIRE;

/** axivex2_sched combinational window: row i presents A[i][t-i], column j presents B[t-j][j]. */
export function lanesComb(s: Sim2): { rows: Lane[]; cols: Lane[] } {
  const { M, N, K } = s.cfg;
  const run = s.state === S_RUN;
  const rows: Lane[] = [];
  const cols: Lane[] = [];
  for (let n = 0; n < M; n++) {
    const k = s.cycleCount - n;
    const valid = run && k >= 0 && k < K;
    rows.push({ valid, last: valid && k === K - 1, data: valid ? s.aMat[n][k] : 0 });
  }
  for (let n = 0; n < N; n++) {
    const k = s.cycleCount - n;
    const valid = run && k >= 0 && k < K;
    cols.push({ valid, last: valid && k === K - 1, data: valid ? s.bMat[k][n] : 0 });
  }
  return { rows, cols };
}

export const lanes2 = (s: Sim2): { rows: Lane[]; cols: Lane[] } => (s.cfg.pipe ? s.q : lanesComb(s));

export function peInputs2(s: Sim2): PEIn[] {
  const { M, N } = s.cfg;
  const { rows, cols } = lanes2(s);
  const out: PEIn[] = [];
  for (let i = 0; i < M; i++) {
    for (let j = 0; j < N; j++) {
      const west = j === 0 ? null : s.pes[i * N + j - 1];
      const north = i === 0 ? null : s.pes[(i - 1) * N + j];
      const aIn = west ? west.aOut : rows[i].data;
      const bIn = north ? north.bOut : cols[j].data;
      out.push({
        aIn, bIn,
        aValid: west ? west.aValidOut : rows[i].valid,
        bValid: north ? north.bValidOut : cols[j].valid,
        aLast: west ? west.aLastOut : rows[i].last,
        bLast: north ? north.bLastOut : cols[j].last,
        product: aIn * bIn,
      });
    }
  }
  return out;
}

export interface CycleView2 {
  state: number; cycleCount: number; cycle: number;
  busy: boolean; done: boolean; cValid: boolean;
  rowLanes: Lane[]; colLanes: Lane[];
  pes: PEIn[]; regs: PE2[];
  firing: boolean[]; activeCount: number; completedCount: number;
}

export function view2(s: Sim2): CycleView2 {
  const { rows, cols } = lanes2(s);
  const pes = peInputs2(s);
  const firing = pes.map((p) => p.aValid && p.bValid);
  return {
    state: s.state, cycleCount: s.cycleCount, cycle: s.cycle,
    busy: isBusy2(s), done: s.state === S_DONE, cValid: s.got.every(Boolean),
    rowLanes: rows, colLanes: cols, pes, regs: s.pes, firing,
    activeCount: firing.filter(Boolean).length,
    completedCount: s.got.filter(Boolean).length,
  };
}

export interface TraceRow2 {
  c: number; st: number; cnt: number; busy: boolean; done: boolean; cv: boolean;
  pes: { a: number; b: number; av: boolean; bv: boolean; last: boolean; acc: number; rv: boolean }[];
}

export function traceRow2(s: Sim2): TraceRow2 {
  const v = view2(s);
  return {
    c: s.cycle, st: s.state, cnt: s.cycleCount, busy: v.busy, done: v.done, cv: v.cValid,
    pes: v.pes.map((p, i) => ({
      a: p.aIn, b: p.bIn, av: p.aValid, bv: p.bValid, last: p.aLast && p.bLast, acc: s.pes[i].acc, rv: s.pes[i].resultValid,
    })),
  };
}

export const cMatrix = (s: Sim2): Matrix => {
  const { M, N } = s.cfg;
  return Array.from({ length: M }, (_, i) => Array.from({ length: N }, (_, j) => s.pes[i * N + j].acc));
};

/**
 * One rising edge. `launch` is the launch strobe (accepted only when !busy). On an accepted launch the
 * operand matrices `mats` are the ones the caller holds stable until done (axivex2_top reads them from a bank).
 */
export function step2(s: Sim2, launch = false, mats?: { A: Matrix; B: Matrix } | null, rstN = true): Sim2 {
  if (!rstN) return createSim2(s.cfg);
  const cfg = s.cfg;
  const inputs = peInputs2(s);
  const busy = isBusy2(s);
  const startAccept = launch && !busy;
  const clearAcc = s.state === S_CLEAR;
  const aMat = mats ? mats.A : s.aMat;
  const bMat = mats ? mats.B : s.bMat;

  const pes: PE2[] = s.pes.map((r, idx) => {
    if (clearAcc) return zeroPE();
    const inp = inputs[idx];
    const next: PE2 = {
      ...r,
      aOut: inp.aIn, bOut: inp.bIn,
      aValidOut: inp.aValid, bValidOut: inp.bValid, aLastOut: inp.aLast, bLastOut: inp.bLast,
      resultValid: false,
    };
    if (inp.aValid && inp.bValid) {
      next.acc = wrapSigned(r.acc + inp.product, cfg.accW);
      if (inp.aLast && inp.bLast) next.resultValid = true;
    }
    return next;
  });

  // result tracker (axivex2_engine): cleared on an accepted launch
  const allNext = s.pes.every((r, p) => s.got[p] || r.resultValid);
  let got = s.got.slice();
  let resultError = s.resultError;
  if (startAccept) {
    got = Array<boolean>(got.length).fill(false);
    resultError = false;
  } else {
    s.pes.forEach((r, p) => {
      if (r.resultValid) {
        if (s.got[p]) resultError = true;
        got[p] = true;
      }
    });
  }

  // controller (array_controller.v)
  const last = lastCycle(cfg);
  const cntMax = 2 ** cntWidth(cfg) - 1;
  let state = s.state;
  let cycleCount = s.cycleCount;
  switch (s.state) {
    case S_IDLE: if (startAccept) state = S_CLEAR; break;
    case S_CLEAR: state = S_RUN; cycleCount = 0; break;
    case S_RUN:
      cycleCount = (s.cycleCount + 1) % (cntMax + 1);
      if (s.cycleCount === last) state = S_RETIRE;
      break;
    case S_RETIRE:
      if (s.cycleCount !== cntMax) cycleCount = s.cycleCount + 1;
      if (allNext) state = S_DONE;
      break;
    case S_DONE: state = startAccept ? S_CLEAR : S_IDLE; break;
  }

  let cycle = s.cycle;
  if (startAccept) cycle = 1;
  else if (s.state !== S_IDLE && s.state !== S_DONE) cycle = s.cycle + 1;

  return {
    cfg, state, cycleCount, cycle, aMat, bMat, pes, got, resultError,
    q: cfg.pipe ? lanesComb(s) : s.q,
  };
}

export interface Job2 { rows: TraceRow2[]; sim: Sim2; C: Matrix }

/** Run one job to DONE; the trace holds the CLEAR..DONE rows exactly like the RTL trace fixtures. */
export function runJob2(cfg: ArrayConfig, A: Matrix, B: Matrix, from?: Sim2): Job2 {
  let s = step2(from ?? createSim2(cfg), true, { A, B });
  const rows: TraceRow2[] = [];
  const limit = 4 * (cfg.M * cfg.N * cfg.K + 64);
  for (let n = 0; n < limit; n++) {
    rows.push(traceRow2(s));
    if (s.state === S_DONE) break;
    s = step2(s);
  }
  if (s.state !== S_DONE) throw new Error("job did not complete");
  return { rows, sim: s, C: cMatrix(s) };
}

export { referenceMatmul };
