import { useMemo } from "react";
import { compareArchitectures, minAccW, lcg, randomMatrix, systolicStats, baselineStats, type ArchStats, type ArrayConfig } from "../engine2";
import type { P2Ctx } from "./useP2";

function Bars({ s, max }: { s: ArchStats; max: number }) {
  const w = 14, h = 56;
  return (
    <svg width={Math.max(40, s.activePerRunCycle.length * (w + 2) + 4)} height={h + 14} role="img" aria-label={`active units per RUN cycle for ${s.name}`}>
      {s.activePerRunCycle.map((a, i) => {
        const bh = max ? (a / max) * h : 0;
        return <rect key={i} x={2 + i * (w + 2)} y={h - bh + 2} width={w} height={bh} fill="#2f81f7"><title>RUN cycle {i}: {a} active</title></rect>;
      })}
      <text x={2} y={h + 12} className="wave-tick">RUN cycle 0…{s.activePerRunCycle.length - 1}</text>
    </svg>
  );
}

const f = (x: number, d = 2) => x.toFixed(d);

export default function P2Compare({ ctx }: { ctx: P2Ctx }) {
  const { cfg, A, B, inputError } = ctx;
  const stats = useMemo(() => (inputError ? null : compareArchitectures(cfg, A, B)), [cfg, A, B, inputError]);
  // scalability: square arrays N x N x N on random data, every row produced by running the models now
  const sweep = useMemo(() => {
    const out: { n: number; base: ArchStats; sys: ArchStats }[] = [];
    for (const n of [2, 3, 4, 5, 6, 8]) {
      const c: ArrayConfig = { M: n, N: n, K: n, dataW: Math.min(cfg.dataW, 8), accW: Math.max(cfg.accW, minAccW(Math.min(cfg.dataW, 8), n)), pipe: cfg.pipe };
      const rnd = lcg(40 + n);
      const a = randomMatrix(n, n, c.dataW, rnd), b = randomMatrix(n, n, c.dataW, rnd);
      out.push({ n, base: baselineStats(c, a, b), sys: systolicStats("sys", c, a, b) });
    }
    return out;
  }, [cfg.dataW, cfg.accW, cfg.pipe]);

  if (!stats) return <div className="panel err">Fix the configuration / matrices on the “P2 Mesh” tab first: {inputError}</div>;
  const base = stats[0];
  const max = Math.max(...stats.map((s) => s.peakActive));
  return (
    <div>
      <div className="panel">
        <b>Same matrices, three architectures</b>
        <div className="muted">Every figure below is computed now by running the cycle-accurate model of that architecture on the matrices of the “P2 Mesh” tab ({cfg.M}×{cfg.K} · {cfg.K}×{cfg.N}); nothing is a stored result.
          <br />RUN = cycles in which operands stream. Total = launch cycle 0 until DONE is visible. Utilisation = MACs / (PEs × RUN). Speed-up = baseline cycles / architecture cycles (not area-normalised).</div>
        <table>
          <thead><tr><th>Architecture</th><th>MAC units</th><th>RUN</th><th>Total</th><th>MACs</th><th>Util. (RUN)</th><th>MAC/cycle (RUN)</th><th>Peak active</th><th>Speed-up RUN</th><th>Speed-up total</th><th>Correct</th></tr></thead>
          <tbody>
            {stats.map((s) => (
              <tr key={s.name}>
                <td>{s.name}</td><td>{s.pes}</td><td>{s.runCycles}</td><td>{s.totalCycles}</td><td>{s.macs}</td><td>{f(s.utilRun, 1)}%</td><td>{f(s.macsPerCycleRun)}</td><td>{s.peakActive}</td>
                <td>{f(base.runCycles / s.runCycles)}×</td><td>{f(base.totalCycles / s.totalCycles)}×</td><td className={s.correct ? "ok" : "err"}>{s.correct ? "PASS" : "FAIL"}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <div className="p2-bars">{stats.map((s) => <div key={s.name}><div className="matrix-title">{s.name}: active MAC units per RUN cycle</div><Bars s={s} max={max} /></div>)}</div>
        <p className="muted">PIPE=1 costs one extra cycle of latency in exchange for a registered scheduler output. Whether that buys clock frequency has to be measured with Vivado timing; this model cannot show it.</p>
      </div>
      <div className="panel">
        <b>Scaling with array size</b> <span className="muted">(square N×N×N, random operands, current DATA_W and PIPE; each row is a fresh run of both models)</span>
        <table>
          <thead><tr><th>N</th><th>PEs</th><th>baseline RUN</th><th>systolic RUN</th><th>speed-up RUN</th><th>PE util.</th><th>baseline total</th><th>systolic total</th><th>speed-up total</th></tr></thead>
          <tbody>{sweep.map(({ n, base: b, sys }) => (
            <tr key={n}><td>{n}</td><td>{n * n}</td><td>{b.runCycles}</td><td>{sys.runCycles}</td><td>{f(b.runCycles / sys.runCycles)}×</td><td>{f(sys.utilRun, 1)}%</td><td>{b.totalCycles}</td><td>{sys.totalCycles}</td><td>{f(b.totalCycles / sys.totalCycles)}×</td></tr>
          ))}</tbody>
        </table>
        <p className="muted">Compute-only speed-up grows with the array, but utilisation of an isolated tile falls (fill and drain). Resource use grows with PE count; see reports/utilization for Yosys 7-series mapping results. Whether a larger array helps end to end depends on the host interface (see the Streaming tab).</p>
      </div>
    </div>
  );
}
