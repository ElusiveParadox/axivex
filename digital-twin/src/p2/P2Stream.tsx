import { useEffect, useMemo, useReducer } from "react";
import {
  createHost, createTop, defaultTopConfig, hostFinished, hostInputs, hostObserve, lcg, randomMatrix, referenceMatmul, runStream, stepTop, topOutputs, requant,
  type HostJob, type HostPlan, type HostState, type StreamRecord, type TopConfig, type TopSim, type ArrayConfig,
} from "../engine2";
import { STATE_NAMES } from "../engine2";
import type { P2Ctx } from "./useP2";

interface Params { banks: 1 | 2; jobs: number; readStall: number; writeStall: number; qShift: number; qRelu: boolean; seed: number }
interface St { params: Params; top: TopSim; host: HostState; records: StreamRecord[]; idx: number; playing: boolean; speedMs: number }
type Act = { type: "next" } | { type: "prev" } | { type: "reset" } | { type: "run" } | { type: "play" } | { type: "pause" } | { type: "speed"; ms: number } | { type: "params"; p: Partial<Params> };

const mkJobs = (arr: ArrayConfig, n: number, seed: number): HostJob[] => {
  const rnd = lcg(seed);
  return Array.from({ length: n }, () => ({ A: randomMatrix(arr.M, arr.K, Math.min(arr.dataW, 6), rnd), B: randomMatrix(arr.K, arr.N, Math.min(arr.dataW, 6), rnd) }));
};
const hash01 = (seed: number, now: number, salt: number) => lcg(seed * 1000003 + now * 7919 + salt * 104729)();
const planOf = (arr: ArrayConfig, p: Params): HostPlan => ({ jobs: mkJobs(arr, p.jobs, p.seed), readStall: p.readStall, writeStall: p.writeStall, qShift: p.qShift, qRelu: p.qRelu, rnd: lcg(p.seed) });
const tcOf = (arr: ArrayConfig, p: Params): TopConfig => ({ ...defaultTopConfig(arr), banks: p.banks });

function init(arr: ArrayConfig, p: Params): St {
  return { params: p, top: createTop(tcOf(arr, p)), host: createHost(planOf(arr, p)), records: [], idx: -1, playing: false, speedMs: 200 };
}

function advance(s: St, arr: ArrayConfig): St {
  if (s.idx < s.records.length - 1) return { ...s, idx: s.idx + 1 };
  const plan = planOf(arr, s.params);
  if (hostFinished(s.host, plan)) return { ...s, playing: false };
  const now = s.top.now;
  const inp = hostInputs(s.host, plan, s.top, { gap: hash01(s.params.seed, now, 1) < plan.writeStall, stall: hash01(s.params.seed, now, 2) < plan.readStall });
  const out = topOutputs(s.top, inp);
  const next = stepTop(s.top, inp);
  const host = hostObserve(s.host, plan, s.top, inp, out, next);
  const records = [...s.records, { now, inp, out, sim: s.top }];
  return { ...s, top: next, host, records, idx: records.length - 1 };
}

export default function P2Stream({ ctx }: { ctx: P2Ctx }) {
  const arr = ctx.cfg;
  const arrKey = `${arr.M}-${arr.N}-${arr.K}-${arr.dataW}-${arr.accW}-${arr.pipe}`;
  const [s, dispatch] = useReducer((st: St, a: Act): St => {
    switch (a.type) {
      case "next": return advance(st, arr);
      case "prev": return { ...st, idx: Math.max(-1, st.idx - 1), playing: false };
      case "reset": return init(arr, st.params);
      case "play": return { ...st, playing: true };
      case "pause": return { ...st, playing: false };
      case "speed": return { ...st, speedMs: a.ms };
      case "params": return { ...init(arr, { ...st.params, ...a.p }), speedMs: st.speedMs };
      case "run": {
        let n = st;
        for (let g = 0; g < 100000; g++) { const m = advance(n, arr); if (m === n || (m.idx === n.idx && m.records.length === n.records.length)) break; n = m; }
        return { ...n, playing: false };
      }
    }
  }, undefined, () => init(arr, { banks: 2, jobs: 4, readStall: 0, writeStall: 0, qShift: 3, qRelu: false, seed: 1 }));

  useEffect(() => { dispatch({ type: "reset" }); }, [arrKey]);   // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => {
    if (!s.playing) return;
    const id = setInterval(() => dispatch({ type: "next" }), s.speedMs);
    return () => clearInterval(id);
  }, [s.playing, s.speedMs]);

  const p = s.params;
  const cur = s.idx >= 0 ? s.records[s.idx] : null;
  const plan = planOf(arr, p);
  const finished = hostFinished(s.host, plan);
  const now = cur ? cur.now : -1;
  const ev = s.host.events.map((e) => ({ ...e }));
  const visible = (x: number) => (x >= 0 && x <= now ? x : -1);

  // side-by-side single bank vs double bank on identical jobs and stalls (full runs of the model)
  const cmp = useMemo(() => {
    const mk = (banks: 1 | 2) => {
      const pl = { ...plan, rnd: lcg(p.seed) };
      const { records, host } = runStream(tcOf(arr, { ...p, banks }), pl);
      const done = host.events.map((e) => e.done);
      const periods = done.slice(1).map((d, i) => d - done[i]);
      const tail = periods.slice(Math.min(2, periods.length - 1));
      const total = host.events[host.events.length - 1].lastRes - host.events[0].firstWrite;
      return {
        banks, cycles: records.length, total, steady: tail.length ? tail.reduce((a, b) => a + b, 0) / tail.length : NaN,
        macPerCycle: (p.jobs * arr.M * arr.N * arr.K) / total,
        overlap: records.filter((r) => r.inp.wrValid && r.out.wrReady && r.out.busy).length,
        correct: host.results.every((r, i) => JSON.stringify(r) === JSON.stringify(referenceMatmul(pl.jobs[i].A, pl.jobs[i].B).flat())),
      };
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
    return [mk(1), mk(2)];
  }, [arrKey, p.jobs, p.readStall, p.writeStall, p.seed]);   // eslint-disable-line react-hooks/exhaustive-deps

  const horizon = Math.max(10, ...s.host.events.map((e) => Math.max(e.lastRes, e.done, e.commit)), now + 1);
  const W = 640, sx = (c: number) => 70 + (c / horizon) * (W - 80);
  const bar = (a: number, b: number, color: string, y: number, key: string, title: string) =>
    a >= 0 && b >= a ? <rect key={key} x={sx(a)} y={y} width={Math.max(2, sx(b + 1) - sx(a))} height={9} fill={color}><title>{title}</title></rect> : null;

  return (
    <div>
      <div className="panel">
        <b>Streaming through the handshake interface</b>
        <div className="muted">Behavioural model of axivex2_top: write channel, commit, double-buffered banks, result stream. The host writes one matrix element per cycle and holds valid until ready (like the RTL testbench). Every cycle shown is one simulated clock edge.</div>
        <div className="p2-form">
          <label>banks<select value={p.banks} onChange={(e) => dispatch({ type: "params", p: { banks: Number(e.target.value) as 1 | 2 } })}><option value={1}>1 (no overlap)</option><option value={2}>2 (double buffered)</option></select></label>
          <label>jobs<input type="number" min={1} max={12} value={p.jobs} style={{ width: 54 }} onChange={(e) => dispatch({ type: "params", p: { jobs: Math.max(1, Math.min(12, Number(e.target.value) || 1)) } })} /></label>
          <label>host read stall %<input type="range" min={0} max={90} step={10} value={p.readStall * 100} onChange={(e) => dispatch({ type: "params", p: { readStall: Number(e.target.value) / 100 } })} /> {Math.round(p.readStall * 100)}</label>
          <label>host write stall %<input type="range" min={0} max={90} step={10} value={p.writeStall * 100} onChange={(e) => dispatch({ type: "params", p: { writeStall: Number(e.target.value) / 100 } })} /> {Math.round(p.writeStall * 100)}</label>
          <label>q_shift<input type="number" min={0} max={31} value={p.qShift} style={{ width: 54 }} onChange={(e) => dispatch({ type: "params", p: { qShift: Math.max(0, Math.min(31, Number(e.target.value) || 0)) } })} /></label>
          <label><input type="checkbox" checked={p.qRelu} onChange={(e) => dispatch({ type: "params", p: { qRelu: e.target.checked } })} /> ReLU</label>
          <label>seed<input type="number" value={p.seed} style={{ width: 70 }} onChange={(e) => dispatch({ type: "params", p: { seed: Number(e.target.value) || 1 } })} /></label>
        </div>
        <div className="ctl-group">
          <button disabled={s.playing || finished && s.idx === s.records.length - 1} onClick={() => dispatch({ type: "next" })}>Next clock</button>
          <button disabled={s.idx < 0 || s.playing} onClick={() => dispatch({ type: "prev" })}>Prev clock</button>
          <button disabled={s.playing || finished} onClick={() => dispatch({ type: "play" })}>Play</button>
          <button disabled={!s.playing} onClick={() => dispatch({ type: "pause" })}>Pause</button>
          <button disabled={s.playing} onClick={() => dispatch({ type: "run" })}>Run all jobs</button>
          <button onClick={() => dispatch({ type: "reset" })}>Reset</button>
          <label className="ctl-speed">Speed <input type="range" min={40} max={800} step={20} value={840 - s.speedMs} onChange={(e) => dispatch({ type: "speed", ms: 840 - Number(e.target.value) })} /> {s.speedMs} ms</label>
        </div>
      </div>

      <div className="cards">
        <div className="card"><h4>Cycle</h4><b>{Math.max(0, now)}</b>{cur && <div className="muted">engine <span className={`st st-${STATE_NAMES[cur.sim.eng.state]}`}>{STATE_NAMES[cur.sim.eng.state]}</span> cnt {cur.sim.eng.cycleCount}</div>}</div>
        <div className="card"><h4>Banks (jobs queued {cur ? cur.out.jobsQueued : 0}/{p.banks})</h4>
          <div className="banks">{Array.from({ length: p.banks }, (_, b) => {
            const sim = cur?.sim;
            const isFill = sim ? (p.banks === 2 ? sim.tail === b : true) : false;
            const isHead = sim ? (p.banks === 2 ? sim.head === b : true) : false;
            const committed = sim ? (sim.count > 0 && isHead) || (sim.count === 2) : false;
            const running = sim ? isHead && sim.launched : false;
            return <div key={b} className={`bank ${running ? "run" : committed ? "full" : isFill ? "fill" : ""}`}>bank {b}<br />{running ? "computing" : committed ? "committed" : isFill ? "host filling" : "free"}</div>;
          })}</div></div>
        <div className="card"><h4>Handshakes</h4>
          <div className="chips">
            <span className={`chip ${cur?.out.wrReady ? "on" : ""}`}>wr_ready {cur ? +cur.out.wrReady : 0}</span>
            <span className={`chip ${cur?.out.commitReady ? "on" : ""}`}>commit_ready {cur ? +cur.out.commitReady : 0}</span>
            <span className={`chip ${cur?.out.resValid ? "on" : ""}`}>res_valid {cur ? +cur.out.resValid : 0}</span>
            <span className="chip">res_ready {cur ? +cur.inp.resReady : 0}</span>
          </div>
          {cur && !cur.out.wrReady && cur.inp.wrValid && <div className="err">backpressure: host write stalled</div>}
          {cur && !cur.out.commitReady && cur.inp.commitValid && <div className="err">backpressure: no free bank</div>}
        </div>
        <div className="card"><h4>Result stream</h4>{cur?.out.resValid ? <div>C[{cur.out.resIndex}] = <b>{cur.out.resData}</b> {p.qShift >= 0 && <span className="muted">→ res_q {cur.out.resQ}</span>}{cur.out.resLast && <em> last</em>}</div> : <span className="muted">idle</span>}
          <div className="muted">err_flags {cur ? cur.out.errFlags.toString(2).padStart(3, "0") : "000"}</div></div>
      </div>

      <div className="panel">
        <b>Job timeline</b> <span className="muted">(load = first write → commit, compute = launch → done, drain = first → last result)</span>
        <svg width={W} height={20 + p.jobs * 16} role="img" aria-label="job timeline">
          {ev.map((e, j) => (
            <g key={j}>
              <text x={4} y={20 + j * 16} className="wave-name">job {j}</text>
              {bar(visible(e.firstWrite), visible(e.commit), "#d29922", 12 + j * 16, `l${j}`, `load job ${j}`)}
              {bar(visible(e.launch), visible(e.done), "#2dd4bf", 12 + j * 16, `c${j}`, `compute job ${j}`)}
              {bar(visible(e.firstRes), visible(e.lastRes), "#c084fc", 12 + j * 16, `d${j}`, `drain job ${j}`)}
            </g>
          ))}
          {now >= 0 && <line x1={sx(now)} x2={sx(now)} y1={0} y2={20 + p.jobs * 16} stroke="#2f81f7" />}
        </svg>
        <span className="legend"><i className="lg" style={{ background: "#d29922" }} />load <i className="lg" style={{ background: "#2dd4bf" }} />compute <i className="lg" style={{ background: "#c084fc" }} />drain</span>
        {finished && s.idx === s.records.length - 1 && (
          <div className="ok">All {p.jobs} jobs drained. Results verified against the textbook product: {s.host.results.every((r, i) => JSON.stringify(r) === JSON.stringify(referenceMatmul(plan.jobs[i].A, plan.jobs[i].B).flat())) ? "PASS" : "FAIL"} ·
            quantised view check: {s.host.results.every((r) => r.every((x) => Number.isInteger(requant(x, p.qShift, p.qRelu, 8)))) ? "ok" : "bad"}</div>
        )}
      </div>

      <div className="panel">
        <b>1 bank vs 2 banks — same jobs, same stalls (complete model runs)</b>
        <table><thead><tr><th>banks</th><th>total cycles (first write → last result)</th><th>steady period (cycles/job)</th><th>MAC/cycle</th><th>writes accepted while engine busy</th><th>results correct</th></tr></thead>
          <tbody>{cmp.map((c) => <tr key={c.banks}><td>{c.banks}</td><td>{c.total}</td><td>{Number.isNaN(c.steady) ? "—" : c.steady.toFixed(1)}</td><td>{c.macPerCycle.toFixed(3)}</td><td>{c.overlap}</td><td className={c.correct ? "ok" : "err"}>{c.correct ? "PASS" : "FAIL"}</td></tr>)}</tbody></table>
        <p className="muted">With a one-element-per-cycle write port the interface, not the array, bounds throughput: loading A and B takes M·K+K·N cycles per job. Double buffering overlaps that load with compute and drain; it cannot make the port faster.</p>
      </div>
    </div>
  );
}
