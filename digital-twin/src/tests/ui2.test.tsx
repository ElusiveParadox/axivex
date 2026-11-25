// @vitest-environment jsdom
import { afterEach, describe, expect, it } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import App from "../App";

afterEach(cleanup);
const click = (name: string | RegExp) => fireEvent.click(screen.getAllByRole("button", { name })[0]);
const readout = () => document.querySelector(".ctl-readout")!.textContent ?? "";

describe("Phase II Digital Twin UI", () => {
  it("P2 Mesh: one Next-clock press = one simulated edge; the default configuration reaches DONE at cycle 13 with PASS", () => {
    render(<App />);
    click("P2 Mesh");
    click("Next clock");
    expect(readout()).toContain("cycle 1");
    expect(readout()).toContain("CLEAR");
    click("Next clock");
    expect(readout()).toContain("RUN");
    click("Prev clock");
    expect(readout()).toContain("CLEAR");
    click("Run to DONE");
    expect(readout()).toContain("cycle 13");
    expect(readout()).toContain("DONE");
    expect(screen.getByText(/PASS — hardware-model C equals/)).toBeTruthy();
  });

  it("P2 Mesh: changing M/N/K re-dimensions the mesh and the matrices; illegal ACC_W is rejected", () => {
    render(<App />);
    click("P2 Mesh");
    click("3×3");
    expect(document.querySelectorAll(".p2-mesh .pe").length).toBe(9);
    click("Run to DONE");
    expect(readout()).toContain("cycle 10");           // K+M+N+1 = 10
    expect(screen.getByText(/PASS — hardware-model C equals/)).toBeTruthy();
    const acc = screen.getByLabelText(/ACC_W/) as HTMLInputElement;
    fireEvent.change(acc, { target: { value: "10" } });
    expect(screen.getByText(/Rejected configuration/)).toBeTruthy();
    expect((screen.getAllByRole("button", { name: "Next clock" })[0] as HTMLButtonElement).disabled).toBe(true);
  });

  it("P2 Mesh: registered scheduler adds one cycle (DONE at 14)", () => {
    render(<App />);
    click("P2 Mesh");
    fireEvent.click(screen.getByLabelText(/PIPE/));
    click("Run to DONE");
    expect(readout()).toContain("cycle 14");
    expect(screen.getByText(/PASS — hardware-model C equals/)).toBeTruthy();
  });

  it("P2 Compare: statistics are computed from the three architecture runs", () => {
    render(<App />);
    click("P2 Compare");
    const rows = Array.from(document.querySelectorAll("table")[0].querySelectorAll("tbody tr")).map((r) => r.textContent ?? "");
    expect(rows.length).toBe(3);
    expect(rows[0]).toContain("Sequential single MAC");
    expect(rows[0]).toContain("64");
    expect(rows[0]).toContain("66");
    expect(rows[1]).toContain("40.0%");
    expect(rows[1]).toContain("6.40×");
    expect(rows[2]).toContain("11");      // PIPE=1 RUN
    expect(rows.every((r) => r.includes("PASS"))).toBe(true);
  });

  it("P2 Streaming: Run all jobs finishes, verifies every result, and double buffering beats a single bank", () => {
    render(<App />);
    click("P2 Streaming");
    click("Run all jobs");
    expect(screen.getByText(/Results verified against the textbook product: PASS/)).toBeTruthy();
    const table = document.querySelectorAll("table")[0];
    const r = Array.from(table.querySelectorAll("tbody tr")).map((x) => Array.from(x.querySelectorAll("td")).map((c) => c.textContent));
    const totalOne = Number(r[0][1]), totalTwo = Number(r[1][1]);
    expect(totalTwo).toBeLessThan(totalOne);
    expect(r[0][4]).toBe("0");                 // single bank: no write while busy
    expect(Number(r[1][4])).toBeGreaterThan(0);
    expect(r.every((x) => x[5] === "PASS")).toBe(true);
  });

  it("P2 Streaming: stepping advances one cycle per press", () => {
    render(<App />);
    click("P2 Streaming");
    click("Next clock");
    click("Next clock");
    click("Next clock");
    const cyc = screen.getByText("Cycle").closest(".card")!.textContent ?? "";
    expect(cyc).toContain("2");
  });
});
