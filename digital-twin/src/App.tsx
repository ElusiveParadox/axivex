import { useState } from "react";
import { useSimulation } from "./engine-hook";
import ControlBar from "./components/ControlBar";
import Overview from "./pages/Overview";
import MatrixInput from "./pages/MatrixInput";
import Mesh from "./pages/Mesh";
import Clock from "./pages/Clock";
import Registers from "./pages/Registers";
import Results from "./pages/Results";
import Architecture from "./pages/Architecture";
import { useP2 } from "./p2/useP2";
import P2Engine from "./p2/P2Engine";
import P2Compare from "./p2/P2Compare";
import P2Stream from "./p2/P2Stream";

const TABS = ["Overview", "Matrix input", "Mesh", "Clock", "Registers & waveforms", "Results", "Architecture", "P2 Mesh", "P2 Compare", "P2 Streaming"] as const;
type Tab = (typeof TABS)[number];

export default function App() {
  const ctx = useSimulation();
  const p2 = useP2();
  const [tab, setTab] = useState<Tab>("Overview");
  return (
    <div className="app">
      <header>
        <span className="logo">AXIVEX</span><span className="sub">Digital Twin · behavioural model of the RTL · Phase I 4×4 + Phase II configurable</span>
      </header>
      <nav>{TABS.map((t) => <button key={t} className={t === tab ? "active" : ""} onClick={() => setTab(t)}>{t}</button>)}</nav>
      {!tab.startsWith("P2") && <ControlBar ctx={ctx} />}
      <main>
        {tab === "Overview" && <Overview ctx={ctx} />}
        {tab === "Matrix input" && <MatrixInput ctx={ctx} />}
        {tab === "Mesh" && <Mesh ctx={ctx} />}
        {tab === "Clock" && <Clock ctx={ctx} />}
        {tab === "Registers & waveforms" && <Registers ctx={ctx} />}
        {tab === "Results" && <Results ctx={ctx} />}
        {tab === "Architecture" && <Architecture ctx={ctx} />}
        {tab === "P2 Mesh" && <P2Engine ctx={p2} />}
        {tab === "P2 Compare" && <P2Compare ctx={p2} />}
        {tab === "P2 Streaming" && <P2Stream ctx={p2} />}
      </main>
    </div>
  );
}
