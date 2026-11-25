import { STATE_NAMES, S_RUN, minAccW, runCycles, totalLatency, dataMax, dataMin, type Matrix } from "../engine2";
import type { P2Ctx, Preset } from "./useP2";

const range = (a: number, b: number) => Array.from({ length: b - a + 1 }, (_, i) => a + i);

function Editor({ title, X, onChange, dataW }: { title: string; X: Matrix; onChange: (m: Matrix) => void; dataW: number }) {
  const cols = X[0]?.length ?? 1;
  return (
    <div className="matrix">
      <div className="matrix-title">{title} ({X.length}×{cols})</div>
      <div style={{ display: "grid", gridTemplateColumns: `repeat(${cols}, 58px)`, gap: 5 }}>
        {X.map((row, i) => row.map((v, j) => (
          <input key={`${i}-${j}`} type="number" className={`cell ${Number.isInteger(v) && v >= dataMin(dataW) && v <= dataMax(dataW) ? "" : "bad"}`} style={{ width: 58 }}
            value={Number.isNaN(v) ? "" : v}
            onChange={(e) => onChange(X.map((r, ri) => r.map((x, cj) => (ri === i && cj === j ? (e.target.value === "" ? NaN : Number(e.target.value)) : x))))} />
        )))}
      </div>
    </div>
  );
}

export default function P2Engine({ ctx }: { ctx: P2Ctx }) {
  const { cfg, A, B, sim, view: v, dispatch, playing, speedMs, canPrev, started, inputError, cfgError, ref, hwC, sel } = ctx;
  const { M, N } = cfg;
  const compact = M * N > 16;
  const done = hwC !== null;
  const match = done && ref ? JSON.stringify(hwC) === JSON.stringify(ref) : null;
  const pe = (i: number, j: number) => i * N + j;
  return (
    <div>
      <div className="panel">
        <b>Configuration</b> <span className="muted">(mirrors the RTL parameters of axivex2_engine; illegal combinations are rejected like the generate-time $error)</span>
        <div className="p2-form">
          {(["M", "N", "K"] as const).map((k) => (
            <label key={k}>{k}<select value={cfg[k]} onChange={(e) => dispatch({ type: "cfg", patch: { [k]: Number(e.target.value) } })}>{range(1, 8).map((n) => <option key={n}>{n}</option>)}</select></label>
          ))}
          <label>DATA_W<select value={cfg.dataW} onChange={(e) => dispatch({ type: "cfg", patch: { dataW: Number(e.target.value) } })}>{[4, 6, 8, 12, 16].map((n) => <option key={n}>{n}</option>)}</select></label>
          <label>ACC_W<input type="number" value={cfg.accW} min={2} max={52} style={{ width: 60 }} onChange={(e) => dispatch({ type: "cfg", patch: { accW: Number(e.target.value) } })} /></label>
          <label><input type="checkbox" checked={cfg.pipe === 1} onChange={(e) => dispatch({ type: "cfg", patch: { pipe: e.target.checked ? 1 : 0 } })} /> PIPE (registered scheduler)</label>
          <button onClick={() => dispatch({ type: "cfg", patch: { M: 2, N: 2, K: 2 } })}>2×2</button>
          <button onClick={() => dispatch({ type: "cfg", patch: { M: 3, N: 3, K: 3 } })}>3×3</button>
          <button onClick={() => dispatch({ type: "cfg", patch: { M: 4, N: 4, K: 4 } })}>4×4</button>
        </div>
        {cfgError ? <div className="err">Rejected configuration: {cfgError}</div>
          : <div className="muted">{M * N} PEs · minimum ACC_W {minAccW(cfg.dataW, cfg.K)} · RUN {runCycles(cfg)} cycles · DONE visible at cycle {totalLatency(cfg)} (closed-form, for comparison with the trace below)</div>}
      </div>

      <div className="panel">
        <div className="ctl-group">
          <button disabled={!!inputError || playing} onClick={() => dispatch({ type: "start" })}>Start</button>
          <button disabled={!playing} onClick={() => dispatch({ type: "pause" })}>Pause</button>
          <button disabled={playing || !started} onClick={() => dispatch({ type: "resume" })}>Resume</button>
          <button disabled={!!inputError || playing} onClick={() => dispatch({ type: "next" })}>Next clock</button>
          <button disabled={!canPrev || playing} onClick={() => dispatch({ type: "prev" })}>Prev clock</button>
          <button disabled={!!inputError || playing} onClick={() => dispatch({ type: "runAll" })}>Run to DONE</button>
          <button onClick={() => dispatch({ type: "reset" })}>Reset</button>
          <label className="ctl-speed">Speed <input type="range" min={80} max={1500} step={20} value={1580 - speedMs} onChange={(e) => dispatch({ type: "speed", ms: 1580 - Number(e.target.value) })} /> {speedMs} ms/clock</label>
        </div>
        <div className="ctl-readout" style={{ marginTop: 8 }}>
          <span>cycle <b>{sim.cycle}</b></span>
          <span>state <b className={`st st-${STATE_NAMES[sim.state]}`}>{STATE_NAMES[sim.state]}</b></span>
          <span>cycle_count <b>{sim.cycleCount}</b></span>
          <span>active PEs <b>{v.activeCount}</b></span>
          <span>results <b>{v.completedCount}/{M * N}</b></span>
        </div>
        {inputError && <div className="err">Input error: {inputError}</div>}
      </div>

      <div className="panel">
        <div className="ctl-group">
          <b>Matrices</b>
          {(["random", "identity", "zero", "ones", "extreme"] as Preset[]).map((p) => <button key={p} onClick={() => dispatch({ type: "preset", p })}>{p}</button>)}
        </div>
        <div className="p2-mats">
          <Editor title="A" X={A} dataW={cfg.dataW} onChange={(m) => dispatch({ type: "setA", A: m })} />
          <Editor title="B" X={B} dataW={cfg.dataW} onChange={(m) => dispatch({ type: "setB", B: m })} />
        </div>
      </div>

      <div className="panel">
        <b>Systolic mesh</b> <span className="muted">A moves east, B moves south; each PE keeps its own accumulator. Click a PE to inspect it.</span>
        <div className="p2-mesh" style={{ gridTemplateColumns: `90px repeat(${N}, ${compact ? 92 : 128}px)` }}>
          <div className="corner">A↓ / B→</div>
          {v.colLanes.map((l, j) => <div key={`b${j}`} className={`lane top ${l.valid ? "on" : ""}`}>B{j} <b>{l.valid ? l.data : "—"}</b>{l.last && <em>last</em>}</div>)}
          {range(0, M - 1).map((i) => (
            <div key={`r${i}`} style={{ display: "contents" }}>
              <div className={`lane ${v.rowLanes[i].valid ? "on" : ""}`}>A{i} <b>{v.rowLanes[i].valid ? v.rowLanes[i].data : "—"}</b>{v.rowLanes[i].last && <em>last</em>}</div>
              {range(0, N - 1).map((j) => {
                const p = pe(i, j), inp = v.pes[p], r = v.regs[p], firing = v.firing[p];
                return (
                  <div key={j} className={`pe ${compact ? "compact" : ""} ${firing ? "firing" : ""} ${sim.got[p] ? "completed" : ""} ${sel === p ? "selected" : ""}`}
                    onClick={() => dispatch({ type: "select", pe: p })}>
                    <div className="pe-head">PE({i},{j}){r.resultValid && <span className="tag res">RV</span>}</div>
                    {!compact && <>
                      <div className="pe-row"><span>A</span><b className={inp.aValid ? "on" : "off"}>{inp.aValid ? inp.aIn : "—"}</b></div>
                      <div className="pe-row"><span>B</span><b className={inp.bValid ? "on" : "off"}>{inp.bValid ? inp.bIn : "—"}</b></div>
                      <div className="pe-row"><span>A×B</span><b className={firing ? "on" : "off"}>{firing ? inp.product : "—"}</b></div>
                    </>}
                    <div className="pe-row acc"><span>ACC</span><b>{r.acc}</b></div>
                    <div className="pe-flags"><span className={inp.aValid ? "f on" : "f"}>Av</span><span className={inp.bValid ? "f on" : "f"}>Bv</span>{!compact && <span className={inp.aLast && inp.bLast ? "f on last" : "f"}>last</span>}</div>
                    {j < N - 1 && <div className={`arrow east ${v.pes[p + 1].aValid ? "flow" : ""}`} />}
                    {i < M - 1 && <div className={`arrow south ${v.pes[p + N].bValid ? "flow" : ""}`} />}
                  </div>
                );
              })}
            </div>
          ))}
        </div>
      </div>

      <div className="panel">
        <b>Selected PE({Math.floor(sel / N)},{sel % N})</b>
        <div className="p2-sel">
          <span>A reg <b>{v.regs[sel]?.aOut}</b></span><span>B reg <b>{v.regs[sel]?.bOut}</b></span>
          <span>A valid <b>{String(v.regs[sel]?.aValidOut)}</b></span><span>B valid <b>{String(v.regs[sel]?.bValidOut)}</b></span>
          <span>accumulator <b>{v.regs[sel]?.acc}</b></span><span>result_valid <b>{String(v.regs[sel]?.resultValid)}</b></span>
        </div>
        <table><thead><tr><th>cycle</th><th>state</th><th>cnt</th><th>A in</th><th>B in</th><th>fire</th><th>acc</th><th>rv</th></tr></thead>
          <tbody>{ctx.rows.map((r, i) => {
            const q = r.pes[sel];
            return <tr key={i} className={i === ctx.rows.length - 1 ? "cur" : ""}><td>{r.c}</td><td>{STATE_NAMES[r.st]}</td><td>{r.cnt}</td><td>{q.av ? q.a : "—"}</td><td>{q.bv ? q.b : "—"}</td><td>{q.av && q.bv ? "MAC" : ""}</td><td>{q.acc}</td><td>{q.rv ? "1" : ""}</td></tr>;
          })}</tbody></table>
      </div>

      <div className="panel">
        <b>Result</b>
        <div className={`verdict ${match === null ? "pending" : match ? "pass" : "fail"}`}>
          {match === null ? "Run the job to DONE to compare with the independent reference" : match ? "PASS — hardware-model C equals the textbook product element by element" : "FAIL — mismatch"}
        </div>
        {hwC && ref && (
          <div className="p2-mats">
            <div><div className="matrix-title">Model C</div><div style={{ display: "grid", gridTemplateColumns: `repeat(${N}, 80px)`, gap: 5 }}>{hwC.flat().map((x, i) => <div key={i} className={`cell ro ${x === ref.flat()[i] ? "good" : "bad"}`} style={{ width: 80 }}>{x}</div>)}</div></div>
            <div><div className="matrix-title">Reference C</div><div style={{ display: "grid", gridTemplateColumns: `repeat(${N}, 80px)`, gap: 5 }}>{ref.flat().map((x, i) => <div key={i} className="cell ro" style={{ width: 80 }}>{x}</div>)}</div></div>
          </div>
        )}
        <div className="muted">RUN cycles observed so far: {ctx.rows.filter((r) => r.st === S_RUN).length}</div>
      </div>
    </div>
  );
}
