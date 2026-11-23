#!/usr/bin/env python3
"""Yosys synthesis sweep (generic gate counts are NOT used: Xilinx 7-series mapping via synth_xilinx).

For each design/configuration: read RTL, chparam, synth_xilinx -family xc7 -flatten, `stat`, and
parse LUT / FF / DSP48E1 / CARRY4 / BRAM / IBUF / OBUF counts.
These are YOSYS technology-mapping results. They are not Vivado results and say nothing about
timing; Vivado numbers (LUT packing, DSP inference details, Fmax) can differ and are pending.

Outputs: reports/utilization/p2_yosys_sweep.{md,json}, raw stat files in reports/synthesis/p2/
"""
import json, os, re, subprocess, sys, datetime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
P1 = ["rtl/mac_unit.v", "rtl/processing_element.v", "rtl/systolic_array_4x4.v", "rtl/input_buffers.v", "rtl/skew_scheduler.v",
      "rtl/array_controller.v", "rtl/output_buffer.v", "rtl/matrix_data_interface.v", "rtl/axivex_top.v"]
P2 = ["rtl/mac_unit.v", "rtl/array_controller.v", "rtl/phase2/axivex2_pe.v", "rtl/phase2/axivex2_array.v", "rtl/phase2/axivex2_sched.v",
      "rtl/phase2/axivex2_engine.v", "rtl/phase2/axivex2_quant.v", "rtl/phase2/axivex2_top.v", "rtl/phase2/baseline_single_mac.v"]

# Ablation: the Phase II engine built from the Phase I PE (keeps the duplicate `result` register).
ABL_DIR = "build/p2/ablate"


def make_ablation():
    os.makedirs(os.path.join(ROOT, ABL_DIR), exist_ok=True)
    s = open(os.path.join(ROOT, "rtl/phase2/axivex2_array.v")).read().replace("axivex2_pe #", "processing_element #").replace("axivex2_array", "axivex2_array_p1pe")
    open(os.path.join(ROOT, ABL_DIR, "array_p1pe.v"), "w").write(s)
    e = open(os.path.join(ROOT, "rtl/phase2/axivex2_engine.v")).read().replace("axivex2_array #", "axivex2_array_p1pe #").replace("axivex2_engine", "axivex2_engine_p1pe")
    open(os.path.join(ROOT, ABL_DIR, "engine_p1pe.v"), "w").write(e)


def parse_cells(stat, top):
    """Cell counts of `top` after flattening. Prefers `stat -json` (stable across Yosys versions); falls back to the text report."""
    import json
    jp = os.path.join(ROOT, stat + ".json")
    if os.path.exists(jp):
        txt = open(jp).read()
        txt = txt[txt.index("{"):]
        d = json.loads(txt)
        mods = d.get("modules", {})
        mod = mods.get("\\" + top) or mods.get(top) or (list(mods.values())[0] if len(mods) == 1 else None)
        if mod:
            c = mod.get("num_cells_by_type") or mod.get("cells") or {}
            c = {k: v for k, v in c.items() if isinstance(v, int) and not k.startswith("$")}
            if c:
                return c
    txt = open(os.path.join(ROOT, stat)).read()
    cells = {}
    for m in re.finditer(r"^\s+([A-Z][A-Z0-9_]+)\s+(\d+)\s*$", txt, re.M):          # Yosys 0.33: "NAME  count"
        cells[m.group(1)] = int(m.group(2))
    for m in re.finditer(r"^\s+(\d+)\s+(?:[\d.]+[KMG]?\s+)?([A-Z][A-Z0-9_]+)\s*$", txt, re.M):   # newer: "count [area] NAME"
        cells.setdefault(m.group(2), int(m.group(1)))
    return cells


def run(name, files, top, params, tag):
    os.makedirs(os.path.join(ROOT, "reports/synthesis/p2"), exist_ok=True)
    stat = f"reports/synthesis/p2/{tag}.stat.txt"
    cp = ("chparam " + " ".join(f"-set {k} {v}" for k, v in params.items()) + f" {top}\n") if params else ""
    script = f"read_verilog {' '.join(files)}\n{cp}hierarchy -check -top {top}\nsynth_xilinx -family xc7 -top {top} -flatten\ncheck -assert\ntee -o {stat} stat\ntee -o {stat}.json stat -json\n"
    reuse = os.environ.get("REUSE") == "1" and os.path.exists(os.path.join(ROOT, stat))
    r = subprocess.CompletedProcess([], 0) if reuse else subprocess.run(["yosys", "-q", "-p", script], cwd=ROOT, capture_output=True, text=True)
    if r.returncode:
        print(r.stdout[-2000:], r.stderr[-2000:])
        raise SystemExit(f"yosys failed for {name}")
    cells = parse_cells(stat, top)
    if not cells:
        raise SystemExit(f"could not parse any cell counts for {name} from {stat}(.json); Yosys output format changed?")
    lut = sum(v for k, v in cells.items() if re.fullmatch(r"LUT[1-6]", k))
    ff = sum(v for k, v in cells.items() if k.startswith("FD"))
    return dict(name=name, top=top, params=params, lut=lut, ff=ff, dsp=cells.get("DSP48E1", 0), carry4=cells.get("CARRY4", 0),
                bram=sum(v for k, v in cells.items() if k.startswith("RAMB")), lutram=sum(v for k, v in cells.items() if k.startswith("RAM")) - sum(v for k, v in cells.items() if k.startswith("RAMB")),
                muxf=sum(v for k, v in cells.items() if k.startswith("MUXF")), ibuf=cells.get("IBUF", 0), obuf=cells.get("OBUF", 0), inv=cells.get("INV", 0),
                stat=stat)


def main():
    make_ablation()
    jobs = []
    jobs.append(("Phase I axivex_top 4x4 (packed 776-bit interface)", P1, "axivex_top", {}, "p1_top"))
    for pipe in (0, 1):
        jobs.append((f"P2 engine 4x4x4 PIPE={pipe}", P2, "axivex2_engine", {"PIPE": pipe}, f"p2_engine_4x4_p{pipe}"))
    jobs.append(("P2 engine 4x4x4 using Phase I PE (ablation)", P2 + ["rtl/processing_element.v", f"{ABL_DIR}/array_p1pe.v", f"{ABL_DIR}/engine_p1pe.v"], "axivex2_engine_p1pe", {}, "p2_engine_4x4_p1pe"))
    jobs.append(("Single-MAC baseline 4x4x4", P2, "baseline_single_mac", {}, "baseline_4x4"))
    for banks in (2, 1):
        for q in (1, 0):
            jobs.append((f"P2 top 4x4x4 banks={banks} QUANT={q}", P2, "axivex2_top", {"NUM_BANKS": banks, "QUANT_EN": q}, f"p2_top_4x4_b{banks}_q{q}"))
    jobs.append(("P2 top 4x4x4 banks=2 PIPE=1", P2, "axivex2_top", {"PIPE": 1}, "p2_top_4x4_p1"))
    for n in (2, 3, 5, 6, 8, 9, 10):
        jobs.append((f"P2 engine {n}x{n}x{n} PIPE=0", P2, "axivex2_engine", {"M": n, "N": n, "K": n}, f"p2_engine_{n}x{n}"))
    for n in (2, 6, 8):
        jobs.append((f"P2 top {n}x{n}x{n} banks=2", P2, "axivex2_top", {"M": n, "N": n, "K": n}, f"p2_top_{n}x{n}_b2"))
    jobs.append(("P2 engine 4x4x4 DATA_W=4 ACC_W=12", P2, "axivex2_engine", {"DATA_W": 4, "ACC_W": 12}, "p2_engine_4x4_d4"))
    jobs.append(("P2 engine 4x4x4 DATA_W=16 ACC_W=40", P2, "axivex2_engine", {"DATA_W": 16, "ACC_W": 40}, "p2_engine_4x4_d16"))
    jobs.append(("P2 engine 4x4x8 (K=8) ACC_W=32", P2, "axivex2_engine", {"K": 8}, "p2_engine_4x4_k8"))
    only = sys.argv[1:]
    res = []
    for (name, files, top, params, tag) in jobs:
        if only and not any(o in tag for o in only):
            continue
        r = run(name, files, top, params, tag)
        print(f"{name:55s} LUT {r['lut']:6d} FF {r['ff']:6d} DSP {r['dsp']:4d} CARRY4 {r['carry4']:5d} IBUF {r['ibuf']:4d} OBUF {r['obuf']:4d}", flush=True)
        res.append(r)
    out = dict(tool=subprocess.run(["yosys", "-V"], capture_output=True, text=True).stdout.strip(),
               date=datetime.date.today().isoformat(), flow="synth_xilinx -family xc7 -flatten", results=res)
    if not only:
        json.dump(out, open(os.path.join(ROOT, "reports/utilization/p2_yosys_sweep.json"), "w"), indent=1)
    return out


if __name__ == "__main__":
    main()
