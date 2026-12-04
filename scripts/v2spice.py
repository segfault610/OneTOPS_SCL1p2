#!/usr/bin/env python3
"""Flat post-route Verilog netlist (OpenROAD write_verilog -include_pwr_gnd) -> SPICE for LVS against the SCL cell CDL.
Usage: v2spice.py in.v cells.cdl out.cdl     Writes a patched copy of cells.cdl (PATCH) next to out.cdl. Filler cells (no subckt in the CDL, no devices) are left out."""
import os, re, sys
src, cdl, dst = sys.argv[1:4]
# vendor CDL bugs: subckt headers missing pins that the cell's devices and LEF have (checked against core_c1d.lef)
PATCH = {"ORND01": "A B C OUT1 VSS VDD"}
lib = open(cdl).read()
for c, pins in PATCH.items():
    lib, k = re.subn(r"^(\.subckt\s+%s)\s+[^\n]*" % c, r"\1 " + pins, lib, flags=re.I | re.M)
    assert k == 1, c
lib = re.sub(r"^(\.inc\w*\s+)\"?([^\"\s/][^\"\s]*)\"?", lambda m: m.group(1) + os.path.join(os.path.dirname(os.path.abspath(cdl)), m.group(2)),
             lib, flags=re.I | re.M)   # relative .include in the vendor CDL -> absolute, since the copy lives elsewhere
cdl = os.path.join(os.path.dirname(os.path.abspath(dst)), "cells_patched.cdl"); open(cdl, "w").write(lib)
order = {m.group(1): m.group(2).split() for m in re.finditer(r"^\.subckt\s+(\S+)\s+([^\n]*)", lib, re.I | re.M)}
v = re.sub(r"//[^\n]*", "", open(src).read())
name = lambda s: re.sub(r"\s+", "", s).lstrip("\\")   # escaped ids: "\\a.b [0]" -> "a.b[0]"
mod = re.search(r"module\s+(\w+)\s*\((.*?)\);(.*?)endmodule", v, re.S)
top, body = mod.group(1), mod.group(3)
ports = []
for d, rng, names in re.findall(r"\b(input|output|inout)\s*(\[\d+:\d+\])?\s*([^;]+);", body):
    for n in names.split(","):
        n = name(n)
        if rng:
            hi, lo = map(int, re.findall(r"\d+", rng))
            ports += ["%s[%d]" % (n, i) for i in range(min(hi, lo), max(hi, lo) + 1)]
        else:
            ports.append(n)
assigns = re.findall(r"\bassign\s+([^=]+)=([^;]+);", body)
if assigns: sys.exit("assign statements not supported: %s" % assigns[:3])
tied = [0, 0]
out, skipped, n = ["* %s from %s\n.SUBCKT %s %s" % (top, src, top, " ".join(ports))], {}, 0
for cell, inst, conns in re.findall(r"^\s*(\w+)\s+(\\?\S+)\s*\((.*?)\);", body, re.S | re.M):
    if cell in ("input", "output", "inout", "wire", "module"): continue
    if cell not in order: skipped[cell] = skipped.get(cell, 0) + 1; continue
    c = {p: name(net) for p, net in re.findall(r"\.(\w+)\s*\(\s*([^()]*?)\s*\)", conns)}
    for pg in ("VDD", "VSS"):   # cells added after global_connect (CTS buffers) have no supply pins in the netlist
        if pg in order[cell] and pg not in c: c[pg] = pg; tied[0] += 1
    for p in order[cell]:   # unconnected pins (e.g. outputs of CTS dummy loads): own floating net each
        if not c.get(p): c[p] = "nc_%s_%s" % (name(inst), p); tied[1] += 1
    out.append("X%s %s %s" % (name(inst), " ".join(c[p] for p in order[cell]), cell)); n += 1
out.append(".ENDS %s" % top)
open(dst, "w").write(".INCLUDE %s\n" % cdl + "\n".join(out) + "\n")
print("%s: %d instances, %d ports; supply pins tied to global VDD/VSS: %d; floating pins: %d; left out (no CDL subckt): %s"
      % (dst, n, len(ports), tied[0], tied[1], skipped))
