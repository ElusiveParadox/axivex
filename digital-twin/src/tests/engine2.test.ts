import { describe, expect, it } from "vitest";
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { resolve } from "node:path";
import {
  DEFAULT_CONFIG, createBase, createSim2, createTop, defaultTopConfig, compareArchitectures, idleIn, lcg, minAccW,
  randomMatrix, referenceMatmul, requant, runBase, runJob2, runStream, step2, stepTop, topOutputs, totalLatency,
  runCycles, validateConfig, validateMatrices, S_DONE, S_RUN,
  type ArrayConfig, type Matrix, type TraceRow2, type TopConfig, type TopIn,
} from "../engine2";
import { runTransaction } from "../engine";

const REF = resolve(__dirname, "../../../reference");
const FIX = resolve(REF, "comparison/fixtures/p2");
const lines = (p: string) => readFileSync(p, "utf8").split("\n").filter((l) => l.trim());
const tagOf = (c: ArrayConfig) => `M${c.M}_N${c.N}_K${c.K}_D${c.dataW}_A${c.accW}_P${c.pipe}`;
const mat = (v: number[], r: number, c: number): Matrix => Array.from({ length: r }, (_, i) => v.slice(i * c, (i + 1) * c));

/** Mirrors ENGINE_CONFIGS in reference/p2_model.py */
const CONFIGS: ArrayConfig[] = [
  [1, 1, 1, 8, 32, 0], [2, 2, 2, 8, 32, 0], [3, 3, 3, 8, 32, 0], [4, 4, 4, 8, 32, 0], [4, 4, 4, 8, 32, 1], [2, 3, 5, 8, 32, 0],
  [5, 2, 3, 8, 32, 1], [3, 4, 7, 12, 32, 0], [4, 4, 4, 8, 18, 0], [4, 4, 8, 8, 19, 1], [3, 3, 3, 4, 10, 1], [4, 4, 4, 16, 40, 0],
  [6, 6, 6, 8, 32, 0], [8, 8, 8, 8, 32, 1],
].map(([M, N, K, dataW, accW, pipe]) => ({ M, N, K, dataW, accW, pipe: pipe as 0 | 1 }));

function readVectors(c: ArrayConfig) {
  const geom = readdirSync(resolve(REF, "test_vectors/p2")).find((f) => f.startsWith(`M${c.M}_N${c.N}_K${c.K}_D${c.dataW}_A${c.accW}_P`))!;
  return lines(resolve(REF, "test_vectors/p2", geom)).map((l) => {
    const t = l.trim().split(/\s+/);
    const v = t.slice(1).map(Number);
    const mk = c.M * c.K, kn = c.K * c.N;
    return { name: t[0], A: mat(v.slice(0, mk), c.M, c.K), B: mat(v.slice(mk, mk + kn), c.K, c.N), C: mat(v.slice(mk + kn), c.M, c.N) };
  });
}

function readTrace(file: string, mn: number): Map<string, TraceRow2[]> {
  const out = new Map<string, TraceRow2[]>();
  for (const l of lines(file)) {
    const t = l.trim().split(/\s+/);
    const n = t.slice(1).map(Number);
    const row: TraceRow2 = {
      c: n[0], st: n[1], cnt: n[2], busy: !!n[3], done: !!n[4], cv: !!n[5],
      pes: Array.from({ length: mn }, (_, p) => {
        const q = n.slice(6 + 7 * p, 6 + 7 * p + 7);
        return { a: q[0], b: q[1], av: !!q[2], bv: !!q[3], last: !!q[4], acc: q[5], rv: !!q[6] };
      }),
    };
    (out.get(t[0]) ?? out.set(t[0], []).get(t[0])!).push(row);
  }
  return out;
}

describe("configuration rules (mirror the RTL generate-time checks)", () => {
  it("accepts every verified configuration", () => {
    for (const c of CONFIGS) expect(validateConfig(c)).toBeNull();
  });
  it("rejects illegal combinations", () => {
    expect(validateConfig({ ...DEFAULT_CONFIG, accW: 17 })).toMatch(/ACC_W/);
    expect(validateConfig({ ...DEFAULT_CONFIG, K: 8, accW: 18 })).toMatch(/ACC_W/);
    expect(validateConfig({ ...DEFAULT_CONFIG, M: 0 })).toMatch(/>= 1/);
    expect(validateConfig({ ...DEFAULT_CONFIG, dataW: 1 })).toMatch(/DATA_W/);
    expect(validateConfig({ ...DEFAULT_CONFIG, pipe: 2 as 0 })).toMatch(/PIPE/);
  });
  it("minimum accumulator width is tight for power-of-two K (real overflow one bit lower)", () => {
    // 4 products of (-128)*(-128) = 65536 needs 18 signed bits; 17 bits would overflow
    expect(minAccW(8, 4)).toBe(18);
    expect(4 * 128 * 128).toBeGreaterThan(2 ** 16 - 1);
    expect(4 * 128 * 128).toBeLessThanOrEqual(2 ** 17 - 1);
  });
  it("rejects out-of-range matrix elements", () => {
    const A = [[200, 0], [0, 0]];
    expect(validateMatrices({ ...DEFAULT_CONFIG, M: 2, N: 2, K: 2 }, A, [[0, 0], [0, 0]])).toMatch(/signed 8-bit/);
  });
});

describe("engine2 model vs independent reference", () => {
  it("matches the textbook product for every configuration (random + extremes)", () => {
    for (const c of CONFIGS) {
      const rnd = lcg(1234 + c.M * 7 + c.K);
      const lo = -(2 ** (c.dataW - 1));
      const cases: [Matrix, Matrix][] = [
        [randomMatrix(c.M, c.K, c.dataW, rnd), randomMatrix(c.K, c.N, c.dataW, rnd)],
        [randomMatrix(c.M, c.K, c.dataW, rnd), randomMatrix(c.K, c.N, c.dataW, rnd)],
        [Array.from({ length: c.M }, () => Array(c.K).fill(lo)), Array.from({ length: c.K }, () => Array(c.N).fill(lo))],
      ];
      for (const [A, B] of cases) {
        const job = runJob2(c, A, B);
        expect(job.C, tagOf(c)).toEqual(referenceMatmul(A, B));
        expect(job.rows.length).toBe(totalLatency(c));
        expect(job.rows.filter((r) => r.st === S_RUN).length).toBe(runCycles(c));
      }
    }
  });
  it("is identical to the Phase I model for the default 4x4x4 configuration, cycle by cycle", () => {
    const rnd = lcg(99);
    for (let t = 0; t < 20; t++) {
      const A = randomMatrix(4, 4, 8, rnd), B = randomMatrix(4, 4, 8, rnd);
      const p1 = runTransaction(A, B);
      const p2 = runJob2(DEFAULT_CONFIG, A, B);
      expect(p2.rows.length).toBe(p1.rows.length);
      p1.rows.forEach((r, i) => {
        const q = p2.rows[i];
        expect([q.c, q.st, q.cnt, q.busy, q.done, q.cv]).toEqual([r.c, r.st, r.cnt, r.busy, r.done, r.cv]);
        expect(q.pes).toEqual(r.pes);
      });
    }
  });
  it("back-to-back jobs and busy launch behave like the RTL", () => {
    const c = DEFAULT_CONFIG;
    const rnd = lcg(5);
    const A1 = randomMatrix(4, 4, 8, rnd), B1 = randomMatrix(4, 4, 8, rnd), A2 = randomMatrix(4, 4, 8, rnd), B2 = randomMatrix(4, 4, 8, rnd);
    const j1 = runJob2(c, A1, B1);
    expect(j1.sim.state).toBe(S_DONE);
    const j2 = runJob2(c, A2, B2, j1.sim);   // launch accepted in the DONE cycle
    expect(j2.C).toEqual(referenceMatmul(A2, B2));
    let s = step2(createSim2(c), true, { A: A1, B: B1 });
    for (let n = 0; n < 6; n++) s = step2(s, true, { A: A1, B: B1 });   // launches while busy are ignored (operands held, as the RTL contract requires)
    for (let n = 0; n < 20 && s.state !== S_DONE; n++) s = step2(s);
    expect(s.pes.map((p) => p.acc)).toEqual(referenceMatmul(A1, B1).flat());
  });
});

describe("engine2 vs RTL per-cycle traces (Icarus Verilog fixtures)", () => {
  for (const c of CONFIGS) {
    const traceFile = resolve(FIX, `trace_${tagOf(c)}.txt`);
    it(`${tagOf(c)}: every traced cycle of every traced job matches the RTL`, () => {
      expect(existsSync(traceFile), "run: TRACE=1 TRACE_N=4 bash scripts/run_p2_engine.sh").toBe(true);
      const traces = readTrace(traceFile, c.M * c.N);
      const vecs = readVectors(c);
      expect(traces.size).toBeGreaterThan(0);
      // the RTL run launched the vectors back to back after reset; chain the model the same way
      let from: ReturnType<typeof createSim2> | undefined;
      let checked = 0;
      for (const v of vecs.slice(0, traces.size)) {
        const job = runJob2(c, v.A, v.B, from);
        from = job.sim;
        const rows = traces.get(v.name)!;
        expect(job.rows.length, v.name).toBe(rows.length);
        rows.forEach((r, i) => expect(job.rows[i], `${v.name} row ${i}`).toEqual(r));
        checked += 1;
      }
      expect(checked).toBe(traces.size);
    });
    it(`${tagOf(c)}: C and cycle counts of every vector match the RTL result file`, () => {
      const resFile = resolve(FIX, `res_${tagOf(c)}.txt`);
      const rtl = lines(resFile).map((l) => l.trim().split(/\s+/));
      const vecs = readVectors(c);
      const seen = new Map<string, number>();
      for (const v of vecs) {
        const k = seen.get(v.name) ?? 0;
        seen.set(v.name, k + 1);
        const line = rtl.filter((t) => t[0] === v.name)[k];
        const [lat, run, , macs, ...vals] = line.slice(1).map(Number);
        const job = runJob2(c, v.A, v.B);
        expect(job.C.flat(), v.name).toEqual(vals);
        expect(job.rows[job.rows.length - 1].c).toBe(lat);
        expect(job.rows.filter((r) => r.st === S_RUN).length).toBe(run);
        expect(c.M * c.N * c.K).toBe(macs);
      }
    });
  }
});

describe("single-MAC baseline model vs RTL", () => {
  const baseFiles = readdirSync(FIX).filter((f) => f.startsWith("baseline_"));
  it("has fixtures", () => expect(baseFiles.length).toBeGreaterThan(3));
  for (const f of baseFiles) {
    const m = /M(\d+)_N(\d+)_K(\d+)_D(\d+)_A(\d+)_P0/.exec(f)!;
    const c: ArrayConfig = { M: +m[1], N: +m[2], K: +m[3], dataW: +m[4], accW: +m[5], pipe: 0 };
    it(`${f}: results and cycle counts equal the RTL`, () => {
      const rtl = lines(resolve(FIX, f)).map((l) => l.trim().split(/\s+/));
      const seen = new Map<string, number>();
      for (const v of readVectors(c)) {
        const k = seen.get(v.name) ?? 0;
        seen.set(v.name, k + 1);
        const [lat, run, , macs, ...vals] = rtl.filter((t) => t[0] === v.name)[k].slice(1).map(Number);
        const job = runBase(c, v.A, v.B);
        expect(job.C.flat()).toEqual(vals);
        expect(job.rows[job.rows.length - 1].c).toBe(lat);
        expect(job.rows.filter((r) => r.fire).length).toBe(run);
        expect(c.M * c.N * c.K).toBe(macs);
      }
    });
  }
  it("a fresh baseline starts idle with zero state", () => {
    const s = createBase(DEFAULT_CONFIG);
    expect(s.state).toBe(0);
    expect(s.cReg.every((x) => x === 0)).toBe(true);
  });
});

describe("handshake top model vs RTL port logs (cycle-exact replay)", () => {
  const logs = existsSync(FIX) ? readdirSync(FIX).filter((f) => f.startsWith("top_") && f.endsWith(".log.txt")) : [];
  it("has fixtures", () => expect(logs.length).toBeGreaterThanOrEqual(6));
  for (const f of logs) {
    it(`${f}: every output of every cycle equals the RTL`, () => {
      const cfgLine = lines(resolve(FIX, f.replace(".log.txt", ".cfg")))[0].split("|")[0].trim().split(/\s+/).map(Number);
      const [M, N, K, dataW, accW, pipe, banks] = cfgLine;
      const tc: TopConfig = { ...defaultTopConfig({ M, N, K, dataW, accW, pipe: pipe as 0 | 1 }), banks: banks as 1 | 2 };
      let s = createTop(tc);
      const rows = lines(resolve(FIX, f));
      let mismatches = 0;
      rows.forEach((l, i) => {
        const [a, b] = l.split("|");
        const x = a.trim().split(/\s+/).map(Number);
        const o = b.trim().split(/\s+/).map(Number);
        const inp: TopIn = {
          rstN: !!x[0], wrValid: !!x[1], wrSel: x[2] as 0 | 1, wrAddr: x[3], wrData: x[4], commitValid: !!x[5],
          resReady: !!x[6], errClr: !!x[7], qShift: x[8], qRelu: !!x[9],
        };
        const got = topOutputs(s, inp);
        const exp = [o[0], o[1], o[2], o[3], o[4], o[5], o[6], o[7], o[8], o[9], o[10]];
        const mine = [+got.wrReady, +got.commitReady, +got.resValid, got.resIndex, +got.resLast, got.resData, got.resQ, +got.busy, +got.done, got.jobsQueued, got.errFlags];
        // outputs of a cycle in which the host holds reset low are not meaningful beyond the first sampled cycle
        if (JSON.stringify(mine) !== JSON.stringify(exp)) {
          mismatches += 1;
          if (mismatches <= 3) throw new Error(`${f} cycle ${i}: model ${mine} vs RTL ${exp}`);
        }
        s = stepTop(s, inp);
      });
      expect(mismatches).toBe(0);
      expect(rows.length).toBeGreaterThan(500);
    });
  }
});

describe("requantiser model vs Python-generated vectors checked against RTL", () => {
  it("matches every sampled vector", () => {
    const file = resolve(FIX, "quant_wide_sample.txt");
    expect(existsSync(file)).toBe(true);
    let n = 0;
    for (const l of lines(file)) {
      const [x, sh, relu, exp] = l.trim().split(/\s+/).map(Number);
      expect(requant(x, sh, !!relu, 8), l).toBe(exp);
      n += 1;
    }
    expect(n).toBeGreaterThan(2000);
  });
});

describe("streaming: bank behaviour and statistics derived from the trace", () => {
  const arr: ArrayConfig = { ...DEFAULT_CONFIG };
  const mkJobs = (n: number, seed: number) => {
    const rnd = lcg(seed);
    return Array.from({ length: n }, () => ({ A: randomMatrix(4, 4, 8, rnd), B: randomMatrix(4, 4, 8, rnd) }));
  };
  const run = (banks: 1 | 2, n: number, stalls = { r: 0, w: 0 }) => {
    const jobs = mkJobs(n, 77);
    const plan = { jobs, readStall: stalls.r, writeStall: stalls.w, qShift: 3, qRelu: false, rnd: lcg(5) };
    const tc: TopConfig = { ...defaultTopConfig(arr), banks };
    return { jobs, ...runStream(tc, plan) };
  };
  it("every job's result stream equals the reference, with and without stalls", () => {
    for (const [banks, st] of [[2, { r: 0, w: 0 }], [1, { r: 0, w: 0 }], [2, { r: 0.4, w: 0.3 }], [1, { r: 0.5, w: 0.2 }]] as const) {
      const { jobs, host } = run(banks, 12, st);
      jobs.forEach((j, i) => expect(host.results[i], `banks ${banks} job ${i}`).toEqual(referenceMatmul(j.A, j.B).flat()));
    }
  });
  it("matches the RTL-measured steady periods: 33 cycles with 2 banks, 47 with 1 bank (4x4x4, no stalls)", () => {
    for (const [banks, period] of [[2, 33], [1, 47]] as const) {
      const { host } = run(banks, 32);
      const d = host.events.map((e) => e.done);
      const periods = d.slice(1).map((x, i) => x - d[i]).slice(4);
      expect(new Set(periods).size).toBe(1);
      expect(periods[0]).toBe(period);
    }
  });
  it("double buffering lets the host write while the engine is busy; a single bank never does", () => {
    const count = (banks: 1 | 2) => run(banks, 10).records.filter((r) => r.inp.wrValid && r.out.wrReady && r.out.busy).length;
    expect(count(2)).toBeGreaterThan(50);
    expect(count(1)).toBe(0);
  });
  it("backpressure: with no draining the third job's writes are stalled", () => {
    const tc: TopConfig = { ...defaultTopConfig(arr), banks: 2 };
    let s = createTop(tc);
    const jobs = mkJobs(3, 9);
    const feed = (sel: 0 | 1, addr: number, data: number) => {
      s = stepTop(s, { ...idleIn(), wrValid: true, wrSel: sel, wrAddr: addr, wrData: data });
    };
    const writeJob = (j: number) => {
      for (let e = 0; e < 16; e++) feed(0, e, jobs[j].A[Math.floor(e / 4)][e % 4]);
      for (let e = 0; e < 16; e++) feed(1, e, jobs[j].B[Math.floor(e / 4)][e % 4]);
      s = stepTop(s, { ...idleIn(), commitValid: true });
    };
    writeJob(0); writeJob(1); writeJob(2);
    for (let n = 0; n < 40; n++) s = stepTop(s, idleIn());       // res_ready stays low
    const out = topOutputs(s, { ...idleIn(), wrValid: true });
    expect(out.jobsQueued).toBe(2);
    expect(out.wrReady).toBe(false);
    expect(out.commitReady).toBe(false);
    expect(out.busy).toBe(false);
  });
  it("incomplete commit is rejected and flagged; data of the bank is kept", () => {
    const tc: TopConfig = { ...defaultTopConfig(arr), banks: 2 };
    let s = createTop(tc);
    s = stepTop(s, { ...idleIn(), wrValid: true, wrSel: 0, wrAddr: 0, wrData: 5 });
    s = stepTop(s, { ...idleIn(), commitValid: true });
    const o = topOutputs(s, idleIn());
    expect(o.errFlags & 2).toBe(2);
    expect(o.jobsQueued).toBe(0);
    s = stepTop(s, { ...idleIn(), errClr: true });
    expect(topOutputs(s, idleIn()).errFlags).toBe(0);
  });
  it("comparison statistics are recomputed from the traces and agree with the RTL measurements", () => {
    const rnd = lcg(3);
    const A = randomMatrix(4, 4, 8, rnd), B = randomMatrix(4, 4, 8, rnd);
    const [base, p0, p1] = compareArchitectures(DEFAULT_CONFIG, A, B);
    expect([base.runCycles, base.totalCycles]).toEqual([64, 66]);
    expect([p0.runCycles, p0.totalCycles]).toEqual([10, 13]);
    expect([p1.runCycles, p1.totalCycles]).toEqual([11, 14]);
    expect(p0.utilRun).toBeCloseTo(40, 6);
    expect(base.utilRun).toBeCloseTo(100, 6);
    expect(p0.peakActive).toBe(12);   // 1,3,6,10,12,12,10,6,3,1 = 64 MACs
    expect([base.correct, p0.correct, p1.correct]).toEqual([true, true, true]);
    // not a lookup table: a different geometry gives different numbers from the same code
    const c2: ArrayConfig = { M: 2, N: 3, K: 5, dataW: 8, accW: 32, pipe: 0 };
    const r2 = compareArchitectures(c2, randomMatrix(2, 5, 8, rnd), randomMatrix(5, 3, 8, rnd));
    expect([r2[0].runCycles, r2[1].runCycles]).toEqual([30, 8]);
  });
});
