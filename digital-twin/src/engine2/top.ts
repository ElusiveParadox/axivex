/**
 * Cycle-accurate model of rtl/phase2/axivex2_top.v: handshake write / commit / result-stream interface,
 * 1 or 2 input banks, engine, optional requantiser. topOutputs() is the combinational view of one cycle
 * (a function of registers AND this cycle's inputs); stepTop() is the rising edge.
 */
import { type ArrayConfig, type Matrix, requant, wrapSigned } from "./config";
import { type Sim2, S_DONE, createSim2, isBusy2, step2 } from "./sim2";

export interface TopConfig { arr: ArrayConfig; banks: 1 | 2; quantEn: boolean; outW: number; shW: number }
export const defaultTopConfig = (arr: ArrayConfig): TopConfig => ({ arr, banks: 2, quantEn: true, outW: 8, shW: 5 });

export interface TopIn {
  rstN: boolean; wrValid: boolean; wrSel: 0 | 1; wrAddr: number; wrData: number;
  commitValid: boolean; resReady: boolean; errClr: boolean; qShift: number; qRelu: boolean;
}
export const idleIn = (): TopIn => ({
  rstN: true, wrValid: false, wrSel: 0, wrAddr: 0, wrData: 0, commitValid: false, resReady: false, errClr: false, qShift: 0, qRelu: false,
});

export interface TopOut {
  wrReady: boolean; commitReady: boolean; resValid: boolean; resIndex: number; resLast: boolean;
  resData: number; resQ: number; busy: boolean; done: boolean; jobsQueued: number; errFlags: number;
}

export interface TopSim {
  tc: TopConfig;
  tail: 0 | 1; head: 0 | 1; count: number; launched: boolean; outPending: boolean; ptr: number;
  /** per bank flat element stores, row-major (A[i*K+k], B[k*N+j]) */
  aStore: number[][]; bStore: number[][];
  aWr: boolean[]; bWr: boolean[];
  eAddr: boolean; eIncomplete: boolean; eResult: boolean;
  eng: Sim2;
  /** cycles since reset (bookkeeping for the UI, not an RTL signal) */
  now: number;
}

export function createTop(tc: TopConfig): TopSim {
  const { M, N, K } = tc.arr;
  return {
    tc, tail: 0, head: 0, count: 0, launched: false, outPending: false, ptr: 0,
    aStore: Array.from({ length: tc.banks }, () => Array<number>(M * K).fill(0)),
    bStore: Array.from({ length: tc.banks }, () => Array<number>(K * N).fill(0)),
    aWr: Array<boolean>(M * K).fill(false), bWr: Array<boolean>(K * N).fill(false),
    eAddr: false, eIncomplete: false, eResult: false, eng: createSim2(tc.arr), now: 0,
  };
}

const bankOf = (s: TopSim, which: 0 | 1): number => (s.tc.banks === 2 ? which : 0);
const toMat = (flat: number[], rows: number, cols: number): Matrix =>
  Array.from({ length: rows }, (_, i) => flat.slice(i * cols, (i + 1) * cols));

/** Matrices of the head bank (what the engine reads). */
export function headMats(s: TopSim): { A: Matrix; B: Matrix } {
  const { M, N, K } = s.tc.arr;
  const hb = bankOf(s, s.head);
  return { A: toMat(s.aStore[hb], M, K), B: toMat(s.bStore[hb], K, N) };
}

export function topOutputs(s: TopSim, inp: TopIn): TopOut {
  const { M, N } = s.tc.arr;
  const mn = M * N;
  const full = s.count === s.tc.banks;
  const resData = s.eng.pes[s.ptr]?.acc ?? 0;
  const resValid = s.outPending;
  return {
    wrReady: !full && !inp.commitValid,
    commitReady: !full,
    resValid, resIndex: s.ptr, resLast: s.ptr === mn - 1,
    resData,
    resQ: s.tc.quantEn ? requant(resData, inp.qShift, inp.qRelu, s.tc.outW) : 0,
    busy: isBusy2(s.eng), done: s.eng.state === S_DONE, jobsQueued: s.count,
    errFlags: (s.eResult ? 4 : 0) | (s.eIncomplete ? 2 : 0) | (s.eAddr ? 1 : 0),
  };
}

export function stepTop(s: TopSim, inp: TopIn): TopSim {
  if (!inp.rstN) return createTop(s.tc);
  const { M, N, K, dataW } = s.tc.arr;
  const an = M * K, bn = K * N;
  const out = topOutputs(s, inp);
  const wrFire = inp.wrValid && out.wrReady;
  const commitFire = inp.commitValid && out.commitReady;
  const complete = s.aWr.every(Boolean) && s.bWr.every(Boolean);
  const commitOk = commitFire && complete;
  const commitBad = commitFire && !complete;
  const addrOk = inp.wrSel ? inp.wrAddr < bn : inp.wrAddr < an;
  const engReady = !isBusy2(s.eng);
  const launch = s.count !== 0 && !s.launched && !s.outPending && engReady;
  const engDone = s.eng.state === S_DONE;
  const resFire = out.resValid && inp.resReady;

  // storage + completeness masks
  const aStore = s.aStore.map((b) => b.slice());
  const bStore = s.bStore.map((b) => b.slice());
  let aWr = s.aWr.slice();
  let bWr = s.bWr.slice();
  const fillBank = bankOf(s, s.tail);
  if (wrFire && addrOk) {
    const v = wrapSigned(inp.wrData, dataW);
    if (!inp.wrSel) { aStore[fillBank][inp.wrAddr] = v; aWr[inp.wrAddr] = true; }
    else { bStore[fillBank][inp.wrAddr] = v; bWr[inp.wrAddr] = true; }
  }
  if (commitOk) { aWr = Array<boolean>(an).fill(false); bWr = Array<boolean>(bn).fill(false); }

  // engine (reads the head bank; launch only when idle-ready)
  const eng = step2(s.eng, launch, headMats(s));

  let { tail, head, launched, outPending, ptr } = s;
  const count = s.count + (commitOk ? 1 : 0) - (engDone ? 1 : 0);
  if (commitOk && s.tc.banks === 2) tail = (tail ^ 1) as 0 | 1;
  if (launch) launched = true;
  if (engDone) {
    launched = false;
    if (s.tc.banks === 2) head = (head ^ 1) as 0 | 1;
    outPending = true;
    ptr = 0;
  } else if (resFire) {
    if (out.resLast) { outPending = false; ptr = 0; } else ptr += 1;
  }

  let { eAddr, eIncomplete, eResult } = s;
  if (inp.errClr) { eAddr = false; eIncomplete = false; eResult = false; }
  else {
    if (wrFire && !addrOk) eAddr = true;
    if (commitBad) eIncomplete = true;
    if (s.eng.resultError) eResult = true;
  }

  return { tc: s.tc, tail, head, count, launched, outPending, ptr, aStore, bStore, aWr, bWr, eAddr, eIncomplete, eResult, eng, now: s.now + 1 };
}

// ---------------------------------------------------------------------------------------------
// Reactive host (same behaviour as the RTL testbench's writer/drainer), used by the UI and tests.
// ---------------------------------------------------------------------------------------------
export interface HostJob { A: Matrix; B: Matrix }

export interface HostPlan {
  jobs: HostJob[];
  /** probability (0..1) that res_ready is low in a cycle; deterministic via `rnd` */
  readStall: number;
  /** probability (0..1) of an idle cycle before each write */
  writeStall: number;
  qShift: number; qRelu: boolean;
  rnd: () => number;
}

export interface HostState {
  job: number;
  /** index into the flattened write list of the current job (A elements then B elements), AN+BN means "commit" */
  elem: number;
  gap: boolean;
  drained: number;
  ridx: number;
  results: number[][];
  events: JobEvent[];
}

export interface JobEvent { firstWrite: number; commit: number; launch: number; done: number; firstRes: number; lastRes: number }
const emptyEvent = (): JobEvent => ({ firstWrite: -1, commit: -1, launch: -1, done: -1, firstRes: -1, lastRes: -1 });

export function createHost(plan: HostPlan): HostState {
  return { job: 0, elem: 0, gap: false, drained: 0, ridx: 0, results: plan.jobs.map(() => []), events: plan.jobs.map(emptyEvent) };
}

export const hostFinished = (h: HostState, plan: HostPlan): boolean => h.drained >= plan.jobs.length;

/** Inputs for the current cycle. `decide` is stateless apart from the random draws, so it is called once per cycle. */
export function hostInputs(h: HostState, plan: HostPlan, s: TopSim, draw: { gap: boolean; stall: boolean }): TopIn {
  const arr = s.tc.arr;
  const an = arr.M * arr.K, bn = arr.K * arr.N;
  const inp = idleIn();
  inp.qShift = plan.qShift; inp.qRelu = plan.qRelu;
  inp.resReady = !draw.stall;
  if (h.job < plan.jobs.length) {
    if (h.elem < an + bn) {
      if (!draw.gap) {
        const job = plan.jobs[h.job];
        inp.wrValid = true;
        if (h.elem < an) { inp.wrSel = 0; inp.wrAddr = h.elem; inp.wrData = job.A[Math.floor(h.elem / arr.K)][h.elem % arr.K]; }
        else {
          const e = h.elem - an;
          inp.wrSel = 1; inp.wrAddr = e; inp.wrData = job.B[Math.floor(e / arr.N)][e % arr.N];
        }
      }
    } else inp.commitValid = true;
  }
  return inp;
}

/** Advance host bookkeeping after the edge for the inputs/outputs of this cycle. */
export function hostObserve(h: HostState, _plan: HostPlan, s: TopSim, inp: TopIn, out: TopOut, next: TopSim): HostState {
  const events = h.events.map((e) => ({ ...e }));
  const results = h.results.map((r) => r.slice());
  let { job, elem, drained, ridx } = h;
  if (inp.wrValid && out.wrReady) {
    if (elem === 0) events[job].firstWrite = s.now;
    elem += 1;
  } else if (inp.commitValid && out.commitReady) {
    events[job].commit = s.now;
    job += 1; elem = 0;
  }
  // launch / done are derived from the model's own signals
  const launchNow = next.launched && !s.launched;
  if (launchNow) {
    const j = events.findIndex((e) => e.launch < 0 && e.commit >= 0);
    if (j >= 0) events[j].launch = s.now;
  }
  if (out.done) {
    const j = events.findIndex((e) => e.done < 0 && e.launch >= 0);
    if (j >= 0) events[j].done = s.now;
  }
  if (out.resValid && inp.resReady) {
    if (ridx === 0) events[drained].firstRes = s.now;
    results[drained].push(out.resData);
    if (out.resLast) { events[drained].lastRes = s.now; drained += 1; ridx = 0; } else ridx += 1;
  }
  return { job, elem, gap: false, drained, ridx, results, events };
}

export interface StreamRecord { now: number; inp: TopIn; out: TopOut; sim: TopSim }

/** Run a whole stream to completion (every job drained). */
export function runStream(tc: TopConfig, plan: HostPlan, maxCycles = 200000): { records: StreamRecord[]; host: HostState; final: TopSim } {
  let s = createTop(tc);
  let h = createHost(plan);
  const records: StreamRecord[] = [];
  for (let n = 0; n < maxCycles && !hostFinished(h, plan); n++) {
    const inp = hostInputs(h, plan, s, { gap: plan.rnd() < plan.writeStall, stall: plan.rnd() < plan.readStall });
    const out = topOutputs(s, inp);
    const next = stepTop(s, inp);
    records.push({ now: s.now, inp, out, sim: s });
    h = hostObserve(h, plan, s, inp, out, next);
    s = next;
  }
  if (!hostFinished(h, plan)) throw new Error("stream did not finish");
  return { records, host: h, final: s };
}
