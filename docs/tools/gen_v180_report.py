"""Generates docs/SMARTCHARGE_v1.8.0_Report.pdf from docs/tools/v180_report_data.json.

Every measured value comes from that JSON, which is filled only from real serial logs
and the owner's reported observations. Fields left null print as "PENDING (owner)".
    python docs/tools/gen_v180_report.py
"""
import json
from xml.sax.saxutils import escape as esc
import os
import sys

from reportlab.lib import colors
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
from reportlab.lib.units import mm
from reportlab.platypus import PageBreak, Paragraph, SimpleDocTemplate, Spacer, Table, TableStyle

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "v180_report_data.json")
OUT = os.path.join(HERE, "..", "SMARTCHARGE_v1.8.0_Report.pdf")

ss = getSampleStyleSheet()
H1 = ParagraphStyle("h1", parent=ss["Heading1"], fontSize=15, spaceAfter=6)
H2 = ParagraphStyle("h2", parent=ss["Heading2"], fontSize=12, spaceBefore=8, spaceAfter=4)
B = ParagraphStyle("b", parent=ss["BodyText"], fontSize=9, leading=12)
S = ParagraphStyle("s", parent=B, fontSize=8, leading=10)
BOX = ParagraphStyle("box", parent=B, backColor=colors.HexColor("#FFF4D6"), borderPadding=5, borderColor=colors.HexColor("#C98A00"), borderWidth=0.6)


def pv(v):
    return "PENDING (owner)" if v is None or v == "" else str(v)


def table(rows, widths, head=True):
    data = [[Paragraph(esc(str(c)), S) for c in r] for r in rows]
    t = Table(data, colWidths=[w * mm for w in widths], repeatRows=1 if head else 0)
    st = [("GRID", (0, 0), (-1, -1), 0.4, colors.grey), ("VALIGN", (0, 0), (-1, -1), "TOP"),
          ("LEFTPADDING", (0, 0), (-1, -1), 3), ("RIGHTPADDING", (0, 0), (-1, -1), 3)]
    if head:
        st.append(("BACKGROUND", (0, 0), (-1, 0), colors.HexColor("#E4E9F2")))
    t.setStyle(TableStyle(st))
    return t


def main():
    d = json.load(open(DATA, encoding="utf-8"))
    el = []
    P = lambda t, s=B: el.append(Paragraph(t, s))
    el.append(Paragraph("SMARTCHARGE v1.8.0 — no-load contactor test: what was done, how and why", H1))
    P(f"Date: {d['date']}. Branch: <font face='Courier'>{d['branch']}</font>. Author of measurements: the owner (physical) "
      "and the serial log of the real ESP32. Software results are labelled as such.")
    P("<b>Scope.</b> RFID tap → relay ON → contactor coil closes → stop → relay OFF → contactor opens. Contactor outputs 2/4 are "
      "disconnected; there is no outlet and no EV charger. <b>This build is not an EV charger and makes no charging claim</b> "
      "(TFT, app and documents).", BOX)
    el.append(Spacer(1, 4))

    el.append(Paragraph("1. Result categories used in this document", H2))
    el.append(table([["Category", "Meaning"],
                     ["MEASURED", "read from the real ESP32 (serial / esptool) or observed and reported by the owner"],
                     ["SOFTWARE", "host unit tests, compile, backend and Flutter tests, simulation — no hardware involved"],
                     ["PENDING", "a physical test that has not been performed or not reported yet"]], [30, 150]))

    el.append(Paragraph("2. Hardware and wiring (owner's statement)", H2))
    el.append(table([["Item", "Detail"]] + [[k, v] for k, v in d["hardware"]], [45, 135]))
    el.append(Paragraph("Continuity (mains OFF, owner's multimeter)", H2))
    el.append(table([["Pair", "Expected", "Owner's result"]] + [[c["pair"], c["expected"], pv(c["result"])] for c in d["continuity"]],
                    [30, 95, 55]))

    el.append(Paragraph("3. Firmware v1.8.0 — changes, how, why", H2))
    el.append(table([["Change", "How", "Why"]] + d["changes"], [45, 80, 55]))
    P(esc(d["baseline"]), S)

    el.append(Paragraph("4. Board and GPIO12 boot behaviour (MEASURED)", H2))
    el.append(table([["Check", "Result", "Source"]] + d["board"], [55, 80, 45]))

    el.append(Paragraph("5. Software verification (SOFTWARE)", H2))
    el.append(table([["Suite", "Result"]] + d["software_tests"], [80, 100]))

    el.append(PageBreak())
    el.append(Paragraph("6. Flash record (MEASURED)", H2))
    el.append(table([["Field", "Value"]] + d["flash"], [55, 125]))

    el.append(Paragraph("7. No-load test results (MEASURED, owner + serial)", H2))
    P("Recorded only from the owner's report and the serial log. Anything not yet done is PENDING.", S)
    el.append(table([["#", "Step", "Expected", "Result", "Source"]] +
                    [[s["n"], s["step"], s["expected"], pv(s["result"]), s["source"]] for s in d["noload"]],
                    [8, 50, 50, 45, 27]))

    el.append(Paragraph("8. CT noise (~9 A with no load)", H2))
    P(esc(d["ct_summary"]))
    el.append(table([["Case (2026-11-28, fw 1.7.3, relay-OFF)", "CT pin AC RMS", "Shown as"]] + d["ct_cases"], [95, 45, 40]))
    if d.get("ct_v180"):
        el.append(Paragraph("v1.8.0 captures", H2))
        el.append(table([["Case", "Result"]] + d["ct_v180"], [70, 110]))
    el.append(Paragraph("Calibration audit", H2))
    el.append(table([["Step", "Finding"]] + d["calibration"], [45, 135]))
    P(f"<b>Calibration status:</b> {esc(d['calibration_status'])}")
    el.append(Paragraph("Statistical noise floor and hysteresis (v1.8.0)", H2))
    P(esc(d["gate_method"]))
    P(f"<b>Root cause statement:</b> {esc(d['ct_root_cause'])}")

    el.append(Paragraph("9. Backend for the demo", H2))
    P(esc(d["backend"]))

    el.append(Paragraph("10. Limitations", H2))
    for x in d["limitations"]:
        P("• " + esc(x))
    el.append(Paragraph("11. Pending physical tests", H2))
    for x in d["pending"]:
        P("• " + esc(x))

    doc = SimpleDocTemplate(OUT, pagesize=A4, leftMargin=15 * mm, rightMargin=15 * mm, topMargin=14 * mm, bottomMargin=14 * mm,
                            title="SMARTCHARGE v1.8.0 Report")
    doc.build(el)
    print("wrote", os.path.abspath(OUT))


if __name__ == "__main__":
    sys.exit(main())
