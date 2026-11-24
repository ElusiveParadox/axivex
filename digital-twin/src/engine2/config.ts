/** AXIVEX Phase II Digital Twin: generalised configuration (mirrors the RTL parameters). */
export type Matrix = number[][];

export interface ArrayConfig {
  M: number;
  N: number;
  K: number;
  dataW: number;
  accW: number;
  /** 1 = registered scheduler outputs (axivex2_sched PIPE=1) */
  pipe: 0 | 1;
}

export const DEFAULT_CONFIG: ArrayConfig = { M: 4, N: 4, K: 4, dataW: 8, accW: 32, pipe: 0 };

export const clog2 = (v: number): number => {
  let x = v - 1;
  let r = 0;
  while (x > 0) { x = Math.floor(x / 2); r += 1; }
  return r;
};

/** Smallest accumulator width the RTL accepts: 2*DATA_W + ceil(log2 K). */
export const minAccW = (dataW: number, k: number): number => 2 * dataW + clog2(k);

/** Same rules as the generate-time $error checks in axivex2_engine.v. Returns null when legal. */
export function validateConfig(c: ArrayConfig): string | null {
  if (![c.M, c.N, c.K, c.dataW, c.accW].every(Number.isInteger)) return "all parameters must be integers";
  if (c.M < 1 || c.N < 1 || c.K < 1) return "M, N, K must be >= 1";
  if (c.dataW < 2) return "DATA_W must be >= 2";
  if (c.accW < minAccW(c.dataW, c.K)) return `ACC_W must be >= 2*DATA_W + ceil(log2 K) = ${minAccW(c.dataW, c.K)}`;
  if (c.accW > 52) return "ACC_W > 52 is not representable in this JavaScript model";
  if (c.pipe !== 0 && c.pipe !== 1) return "PIPE must be 0 or 1";
  if (c.M * c.N > 144) return "model limited to 144 PEs";
  return null;
}

/** Last RUN-state cycle_count value: K + M + N - 3 + PIPE. */
export const lastCycle = (c: ArrayConfig): number => c.K + c.M + c.N - 3 + c.pipe;
/** RUN window length: K + M + N - 2 + PIPE. */
export const runCycles = (c: ArrayConfig): number => lastCycle(c) + 1;
/** Cycle index at which DONE is visible (start-high cycle = 0): CLEAR + RUN + RETIRE + 1. */
export const totalLatency = (c: ArrayConfig): number => runCycles(c) + 3;
/** Width of the controller counter (axivex2_engine CNT_W). */
export const cntWidth = (c: ArrayConfig): number => clog2(c.K + c.M + c.N + c.pipe + 2);

export const dataMin = (w: number): number => -(2 ** (w - 1));
export const dataMax = (w: number): number => 2 ** (w - 1) - 1;

/** Wrap to a signed two's-complement value of `w` bits. */
export function wrapSigned(v: number, w: number): number {
  const m = 2 ** w;
  const r = ((v % m) + m) % m;
  return r >= m / 2 ? r - m : r;
}

export function zeroMatrix(r: number, c: number): Matrix {
  return Array.from({ length: r }, () => Array<number>(c).fill(0));
}

export function referenceMatmul(A: Matrix, B: Matrix): Matrix {
  const m = A.length, kd = A[0].length, n = B[0].length;
  const C = zeroMatrix(m, n);
  for (let i = 0; i < m; i++)
    for (let j = 0; j < n; j++)
      for (let k = 0; k < kd; k++) C[i][j] += A[i][k] * B[k][j];
  return C;
}

export function validateMatrices(c: ArrayConfig, A: Matrix, B: Matrix): string | null {
  if (A.length !== c.M || A.some((r) => r.length !== c.K)) return `A must be ${c.M}x${c.K}`;
  if (B.length !== c.K || B.some((r) => r.length !== c.N)) return `B must be ${c.K}x${c.N}`;
  const lo = dataMin(c.dataW), hi = dataMax(c.dataW);
  for (const [name, X] of [["A", A], ["B", B]] as const)
    for (let i = 0; i < X.length; i++)
      for (let j = 0; j < X[i].length; j++)
        if (!Number.isInteger(X[i][j]) || X[i][j] < lo || X[i][j] > hi)
          return `${name}[${i}][${j}] = ${X[i][j]} is not a signed ${c.dataW}-bit value (${lo}..${hi})`;
  return null;
}

/** Deterministic PRNG so UI examples and tests are reproducible. */
export function lcg(seed: number): () => number {
  let s = seed >>> 0;
  return () => {
    s = (Math.imul(s, 1664525) + 1013904223) >>> 0;
    return s / 4294967296;
  };
}

export function randomMatrix(rows: number, cols: number, dataW: number, rnd: () => number): Matrix {
  const lo = dataMin(dataW), hi = dataMax(dataW);
  return Array.from({ length: rows }, () => Array.from({ length: cols }, () => lo + Math.floor(rnd() * (hi - lo + 1))));
}

/** Round-half-up requantiser, reference for axivex2_quant (integer arithmetic only). */
export function requant(x: number, shift: number, relu: boolean, outW: number): number {
  const rnd = shift > 0 ? 2 ** (shift - 1) : 0;
  let r = Math.floor((x + rnd) / 2 ** shift);
  if (relu && r < 0) r = 0;
  return Math.max(-(2 ** (outW - 1)), Math.min(2 ** (outW - 1) - 1, r));
}
