#!/usr/bin/env python3
# klayout -b -r scripts/lef_obs.py : add GDS metal1/metal2 that the vendor abstract omits (seen under NND201 IN2) to
# syn/core_snapped.lef as OBS, so the router cannot drop a via1 on it next to a contact (9.3.1/9.4.1), and cell poly /
# diffusion edges away from pins as via1 OBS (VIA_OBS, see below). Run after snap_lef.py.
import glob, os, re, pya
root = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
ref = glob.glob(root + "/pdk_kit/digital/my_dtech/*/open_source_scl_c1d/open_pdks/sclc1d/libs.ref/digital_c1d")[0]
gds = pya.Layout(); gds.read(ref + "/gds/core_c1d.gds")
m1, m2 = gds.layer(8, 0), gds.layer(10, 0); dbu = gds.dbu
fn = root + "/syn/core_snapped.lef"; txt = open(fn).read()
VIA_OBS = os.environ.get("VIA_OBS", "1") == "1"   # block router via1 over cell poly/diffusion edges away from pins (see below); VIA_OBS=0 to turn off
PIN_KEEPOUT = float(os.environ.get("PIN_KEEPOUT", "2.0"))   # um around signal pins left free of the via1 obstruction
def fix(mm):
    name, body = mm.group(1), mm.group(2)
    cell = gds.cell(name)
    if cell is None: return mm.group(0)
    add = ""
    for lname, li in (("metal1", m1), ("metal2", m2)):   # metal2: e.g. ADNR01 pin B pad is 0.2 um taller in GDS (10.1.1)
        have = pya.Region()
        for lay in re.finditer(r"LAYER (\w+) ;((?:\s*RECT [^;]*;)*)", body):
            if lay.group(1) == lname:
                for r in re.finditer(r"RECT\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)", lay.group(2)):
                    x1, y1, x2, y2 = (round(float(v) / dbu) for v in r.groups()); have.insert(pya.Box(x1, y1, x2, y2))
        miss = (pya.Region(cell.begin_shapes_rec(li)).merged() - have.merged())
        rects = [t.bbox() for p in miss.each_merged() for t in p.decompose_trapezoids()]
        if rects:
            add += "      LAYER %s ;\n" % lname + "".join("        RECT %.3f %.3f %.3f %.3f ;\n" % tuple(v * dbu for v in (b.left, b.bottom, b.right, b.top)) for b in rects)
            if lname == "metal2": print("metal2 added to", name, len(rects))
    if VIA_OBS:
        # poly, shrunk by 0.3 um, as via1 obstruction: the router keeps its via1 SPACING (1.5 um) from it, so a routed
        # via1 ends up >= 1.2 um from the real poly (9.4.1). Not within PIN_KEEPOUT of a signal pin: blocking poly
        # there too left no pin access (205 x DRT-0073); vias on the pin pads are removed after routing (fix_pin_vias.py).
        pins = pya.Region()
        for p in re.finditer(r"\n\s*PIN (\w+)\b(.*?)\n\s*END \1\b", body, re.S):
            if re.search(r"USE\s+(POWER|GROUND)", p.group(2)) or p.group(1) in ("VDD", "VSS"): continue
            for r in re.finditer(r"RECT\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)", p.group(2)):
                pins.insert(pya.Box(*(round(float(v) / dbu) for v in r.groups())))
        keep = pya.Region(cell.begin_shapes_rec(gds.layer(4, 0))).merged().sized(-round(0.3 / dbu))
        # diffusion edges too (guideline 6: no via across a diffusion edge), as 10 nm strips
        keep += pya.Region(cell.begin_shapes_rec(gds.layer(2, 0))).merged().edges().extended(5, 5, 5, 5, True)
        keep -= pins.sized(round(PIN_KEEPOUT / dbu))
        vr = [t.bbox() for p in keep.merged().each_merged() for t in p.decompose_trapezoids()]
        if vr:
            g = round(0.005 / dbu)   # snap outward to the manufacturing grid (TritonRoute rejects off-grid cut shapes: DRT-0320)
            vr = [pya.Box(b.left // g * g, b.bottom // g * g, -(-b.right // g) * g, -(-b.top // g) * g) for b in vr]
            add += "      LAYER via1 ;\n" + "".join("        RECT %.3f %.3f %.3f %.3f ;\n" % tuple(v * dbu for v in (b.left, b.bottom, b.right, b.top)) for b in vr)
    if not add: return mm.group(0)
    i = body.rfind("\n  END")   # closing END of the OBS block (last macro-level END)
    if "OBS" not in body or i < 0: return mm.group(0)
    i += 1
    return mm.group(0).replace(body, body[:i] + add + body[i:])
txt2, n = re.subn(r"(?<=\n)macro (\w+)\b(.*?)(?=\nEND \1\b)", lambda m: fix(m), txt, flags=re.S | re.I)
open(fn, "w").write(txt2); print("macros processed", n)
