/**
 * Statistics computed ONLY from execution traces of the selected architecture. Nothing here is a lookup of a
 * pre-computed result: change the matrices or configuration and every figure is recomputed from a fresh run.
 */
import { type ArrayConfig, type Matrix, referenceMatmul } from "./config";
import { type TraceRow2, S_RUN, runJob2 } from "./sim2";
import { type BaseRow, B_RUN, runBase } from "./baseline";

export interface ArchStats {
  name: string;
  pes: number;
  /** cycles in which operands stream (systolic RUN rows; baseline RUN rows) */
  runCycles: number;
  /** start-high cycle 0 to the cycle DONE is visible */
  totalCycles: number;
  macs: number;
  /** MACs / (PEs x RUN cycles), percent */
  utilRun: number;
  macsPerCycleRun: number;
  macsPerCycleTotal: number;
  peakActive: number;
  activePerRunCycle: number[];
  correct: boolean;
  C: Matrix;
}

export function systolicStats(name: string, cfg: ArrayConfig, A: Matrix, B: Matrix): ArchStats {
  const job = runJob2(cfg, A, B);
  const run = job.rows.filter((r: TraceRow2) => r.st === S_RUN);
  const active = run.map((r) => r.pes.filter((p) => p.av && p.bv).length);
  const macs = active.reduce((a, b) => a + b, 0);
  const pes = cfg.M * cfg.N;
  const total = job.rows[job.rows.length - 1].c;
  return {
    name, pes, runCycles: run.length, totalCycles: total, macs,
    utilRun: (100 * macs) / (pes * run.length), macsPerCycleRun: macs / run.length, macsPerCycleTotal: macs / total,
    peakActive: Math.max(...active), activePerRunCycle: active,
    correct: JSON.stringify(job.C) === JSON.stringify(referenceMatmul(A, B)), C: job.C,
  };
}

export function baselineStats(cfg: ArrayConfig, A: Matrix, B: Matrix): ArchStats {
  const job = runBase(cfg, A, B);
  const run = job.rows.filter((r: BaseRow) => r.st === B_RUN);
  const active: number[] = run.map((r) => (r.fire ? 1 : 0));
  const macs = active.reduce((a, b) => a + b, 0);
  const total = job.rows[job.rows.length - 1].c;
  return {
    name: "Sequential single MAC", pes: 1, runCycles: run.length, totalCycles: total, macs,
    utilRun: (100 * macs) / run.length, macsPerCycleRun: macs / run.length, macsPerCycleTotal: macs / total,
    peakActive: 1, activePerRunCycle: active,
    correct: JSON.stringify(job.C) === JSON.stringify(referenceMatmul(A, B)), C: job.C,
  };
}

/** Same matrices through the baseline and both systolic variants (PIPE 0 and 1). */
export function compareArchitectures(cfg: ArrayConfig, A: Matrix, B: Matrix): ArchStats[] {
  return [
    baselineStats(cfg, A, B),
    systolicStats("Systolic, combinational scheduler (PIPE=0)", { ...cfg, pipe: 0 }, A, B),
    systolicStats("Systolic, registered scheduler (PIPE=1)", { ...cfg, pipe: 1 }, A, B),
  ];
}

export interface StreamSummary {
  jobs: number;
  totalCycles: number;
  steadyPeriod: number;
  macPerCycle: number;
  loadCycles: number;
  computeCycles: number;
  drainCycles: number;
  writesWhileBusy: number;
}
