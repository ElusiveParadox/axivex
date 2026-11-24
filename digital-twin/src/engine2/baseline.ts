/** Cycle-accurate model of rtl/phase2/baseline_single_mac.v: ONE MAC unit, loops i, j, k (k innermost). */
import { type ArrayConfig, type Matrix, wrapSigned, zeroMatrix } from "./config";

export const B_IDLE = 0, B_CLEAR = 1, B_RUN = 2, B_DONE = 3;
export const BASE_STATE_NAMES = ["IDLE", "CLEAR", "RUN", "DONE"] as const;

export interface BaseSim {
  cfg: ArrayConfig;
  state: number;
  ci: number; cj: number; ck: number;
  acc: number;
  cReg: number[];
  cValid: boolean;
  cycle: number;
  aMat: Matrix;
  bMat: Matrix;
}

export function createBase(cfg: ArrayConfig): BaseSim {
  return {
    cfg, state: B_IDLE, ci: 0, cj: 0, ck: 0, acc: 0, cReg: Array<number>(cfg.M * cfg.N).fill(0), cValid: false, cycle: 0,
    aMat: zeroMatrix(cfg.M, cfg.K), bMat: zeroMatrix(cfg.K, cfg.N),
  };
}

export const baseBusy = (s: BaseSim): boolean => s.state === B_CLEAR || s.state === B_RUN;

/** The single MAC's operands and whether it fires in the current cycle. */
export function baseView(s: BaseSim): { a: number; b: number; fire: boolean; product: number } {
  const fire = s.state === B_RUN;
  const a = fire ? s.aMat[s.ci][s.ck] : 0;
  const b = fire ? s.bMat[s.ck][s.cj] : 0;
  return { a, b, fire, product: a * b };
}

export function stepBase(s: BaseSim, launch = false, mats?: { A: Matrix; B: Matrix } | null, rstN = true): BaseSim {
  if (!rstN) return createBase(s.cfg);
  const { M, N, K, accW } = s.cfg;
  const accept = launch && !baseBusy(s);
  const n: BaseSim = { ...s, cReg: s.cReg.slice(), aMat: mats ? mats.A : s.aMat, bMat: mats ? mats.B : s.bMat };
  if (accept) n.cValid = false;
  switch (s.state) {
    case B_IDLE: if (accept) n.state = B_CLEAR; break;
    case B_CLEAR:
      n.ci = 0; n.cj = 0; n.ck = 0; n.acc = 0; n.cReg.fill(0); n.state = B_RUN; break;
    case B_RUN: {
      const accNext = wrapSigned(s.acc + s.aMat[s.ci][s.ck] * s.bMat[s.ck][s.cj], accW);
      if (s.ck === K - 1) {
        n.cReg[s.ci * N + s.cj] = accNext;
        n.acc = 0; n.ck = 0;
        if (s.cj === N - 1) {
          n.cj = 0;
          if (s.ci === M - 1) { n.ci = 0; n.state = B_DONE; n.cValid = true; } else n.ci = s.ci + 1;
        } else n.cj = s.cj + 1;
      } else { n.acc = accNext; n.ck = s.ck + 1; }
      break;
    }
    case B_DONE: n.state = accept ? B_CLEAR : B_IDLE; break;
  }
  if (accept) n.cycle = 1;
  else if (s.state !== B_IDLE && s.state !== B_DONE) n.cycle = s.cycle + 1;
  return n;
}

export interface BaseRow { c: number; st: number; ci: number; cj: number; ck: number; acc: number; fire: boolean }

export function runBase(cfg: ArrayConfig, A: Matrix, B: Matrix): { rows: BaseRow[]; C: Matrix; sim: BaseSim } {
  let s = stepBase(createBase(cfg), true, { A, B });
  const rows: BaseRow[] = [];
  const limit = 4 * (cfg.M * cfg.N * cfg.K + 64);
  for (let n = 0; n < limit; n++) {
    rows.push({ c: s.cycle, st: s.state, ci: s.ci, cj: s.cj, ck: s.ck, acc: s.acc, fire: baseView(s).fire });
    if (s.state === B_DONE) break;
    s = stepBase(s);
  }
  if (s.state !== B_DONE) throw new Error("baseline did not complete");
  const C = Array.from({ length: cfg.M }, (_, i) => s.cReg.slice(i * cfg.N, (i + 1) * cfg.N));
  return { rows, C, sim: s };
}
