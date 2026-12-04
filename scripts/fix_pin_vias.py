# klayout -b -r scripts/fix_pin_vias.py [-rd gds=pnr/out/accel_top.gds] [-rd out=<same>]
# Remove router via1s that land on a std-cell signal pin pad. Every SCL signal pin is a metal1 + via1 + metal2 pad, so
# the cell already connects both layers there. TritonRoute still drops its own via1 inside the pad, off centre to line
# up with its tracks, and that via breaks 9.4.1 (via to poly), guideline 6 (via on diffusion edge) or 10.1.1 (metal2
# spacing). A via is removed only if every routed metal1/metal2 shape that touches it also touches the pad on the same
# layer, so connectivity is kept through the cell's own via. Others are kept and listed.
import os, re, pya
root = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
src = globals().get("gds", root + "/pnr/out/accel_top.gds")
dst = globals().get("out", src)
ly = pya.Layout(); ly.read(src); dbu = ly.dbu
top = [c for c in ly.top_cells() if c.name == "accel_top"][0]
M1, V1, M2 = ly.layer(8, 0), ly.layer(9, 0), ly.layer(10, 0)

# signal pin pads (cell-local, dbu) from the LEF the router used
lef = open(root + "/syn/core_snapped.lef").read()
pads = {}
for m in re.finditer(r"(?<=\n)macro (\w+)\b(.*?)(?=\nEND \1\b)", lef, re.S | re.I):
    for p in re.finditer(r"\n\s*PIN (\w+)\b(.*?)\n\s*END \1\b", m.group(2), re.S):
        if p.group(1) in ("VDD", "VSS") or re.search(r"USE\s+(POWER|GROUND)", p.group(2)): continue
        for lay in re.finditer(r"LAYER (\w+) ;((?:\s*RECT[^;]*;)*)", p.group(2)):
            if lay.group(1) != "metal2": continue
            for r in re.findall(r"RECT\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)", lay.group(2)):
                pads.setdefault(m.group(1), []).append((p.group(1), pya.Box(*(round(float(v) / dbu) for v in r))))

def layer_region(cell, li, trans):
    return pya.Region(cell.begin_shapes_rec(li)).transformed(trans)

via_insts = [i for i in top.each_inst() if not i.cell.is_proxy() and i.cell.name.startswith("VIA")
             and not i.cell.bbox_per_layer(V1).empty()]

def routed_near(li, win, skip):
    """top-level wires and via landings on layer li overlapping win, except via instance skip"""
    r = pya.Region()
    for sh in top.shapes(li).each_overlapping(win): r.insert(sh.polygon)
    for i in top.each_overlapping_inst(win):
        if i.cell.name.startswith("VIA") and i != skip: r += layer_region(i.cell, li, i.cplx_trans)
    return r

removed, kept = [], []
for vi in via_insts:
    cut = layer_region(vi.cell, V1, vi.cplx_trans).bbox()
    for ci in top.each_overlapping_inst(cut):
        cname = ci.cell.name
        if cname not in pads: continue
        hit = [(pin, b.transformed(ci.cplx_trans)) for pin, b in pads[cname] if b.transformed(ci.cplx_trans).overlaps(cut)]
        if not hit: continue
        pin, pad = hit[0]
        # the cell must have its own via1 on this pad
        if ci.cell.begin_shapes_rec_overlapping(V1, pad.transformed(ci.cplx_trans.inverted())).at_end():
            kept.append((cname, pin, cut.center(), "no cell via on pad")); break
        padr = pya.Region(pad).sized(1)
        ok = True
        for li in (M1, M2):
            land = layer_region(vi.cell, li, vi.cplx_trans)
            win = land.bbox().enlarged(round(20 / dbu), round(20 / dbu))
            for poly in routed_near(li, win, vi).merged().interacting(land.sized(1)).each():
                if pya.Region(poly).interacting(padr).is_empty(): ok = False
        if ok:
            removed.append((cname, pin, cut.center())); vi.delete()
        else:
            kept.append((cname, pin, cut.center(), "a routed shape reaches the pin only through this via"))
        break

ly.write(dst)
print("router via1s on signal pin pads: removed %d, kept %d -> %s" % (len(removed), len(kept), dst))
for c, p, xy in removed: print("  removed  %-7s %-4s at %.2f,%.2f" % (c, p, xy.x * dbu, xy.y * dbu))
for c, p, xy, why in kept: print("  kept     %-7s %-4s at %.2f,%.2f (%s)" % (c, p, xy.x * dbu, xy.y * dbu, why))
