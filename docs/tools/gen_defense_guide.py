"""Generates docs/DEFENSE_GUIDE.md.

  python docs/tools/gen_defense_guide.py          (from D:/app or the repo root)

"What it does" comes from each file's own header comment (so it follows the code);
"why" and the examiner questions come from defense_guide_data.py.
"""
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import defense_guide_data as D  # noqa: E402

ROOT = HERE.parent.parent
# Working tree (D:/app) vs GitHub repo layout
LAYOUTS = {
    "firmware/smartcharge_wallbox/": ["firmware/smartcharge_wallbox/", "Firmware/Main/smartcharge_wallbox/"],
    "firmware/test/": ["firmware/test/", "Firmware/Host-Unit-Tests/"],
    "firmware/tools/": ["firmware/tools/", "Testing/Bench-Tools/"],
    "firmware/relay_bench_test/": ["firmware/relay_bench_test/", "Firmware/Bringup-Sketches/relay_bench_test/"],
    "cloud/": ["cloud/", "Backend/cloud/"],
    "smartcharge/": ["smartcharge/", "Flutter-App/smartcharge/"],
    "edge_ai/": ["edge_ai/", "Edge-AI/"],
}
EXT = (".h", ".cpp", ".ino", ".sh", ".py", ".js", ".mjs", ".dart")
SKIP = ("node_modules", "/build", ".build", "/libraries/", "/.dart_tool", "/fixtures/", "__pycache__", "/out.txt")


def resolve(logical: str) -> Path | None:
    for k, alts in LAYOUTS.items():
        if logical.startswith(k):
            for a in alts:
                p = ROOT / (a + logical[len(k):])
                if p.exists():
                    return p
    p = ROOT / logical
    return p if p.exists() else None


def logical_files(prefix: str) -> list[str]:
    base = resolve(prefix)
    if base is None:
        return []
    if base.is_file():
        return [prefix]
    out = []
    for p in sorted(base.rglob("*")):
        if p.is_file() and p.suffix in EXT and not any(s in "/" + p.as_posix() for s in SKIP):
            out.append(prefix + p.relative_to(base).as_posix())
    return out


def header(p: Path) -> str:
    lines = p.read_text(encoding="utf-8", errors="replace").splitlines()
    out, in_doc = [], False
    for raw in lines[:60]:
        s = raw.strip()
        if not s:
            if out:
                break
            continue
        if s.startswith(("#pragma", "#!", "import ", "from ", "#include", "library", "@", "set -", "cd ")):
            if out:
                break
            continue
        if s.startswith(('"""', "'''")):
            t = s.strip("\"'").strip()
            if t:
                out.append(t)
            in_doc = not (s.count('"""') == 2 or s.count("'''") == 2 or (len(s) > 3 and s.endswith(('"""', "'''"))))
            if not in_doc:
                break
            continue
        if in_doc:
            if s.endswith(('"""', "'''")):
                t = s.strip("\"'").strip()
                if t:
                    out.append(t)
                break
            out.append(s)
            continue
        m = re.match(r"^(//+|#|\*|/\*\*?)\s?(.*)$", s)
        if m:
            t = m.group(2).strip().rstrip("*/").strip()
            if t and not set(t) <= set("─=-*/ "):
                out.append(t)
            continue
        break
    return re.sub(r"\s+", " ", " ".join(out))


def fallback(p: Path) -> str:
    if p.suffix == ".cpp" and p.with_suffix(".h").exists():
        h = header(p.with_suffix(".h"))
        if h:
            return f"Implementation of `{p.with_suffix('.h').name}` — {h}"
    text = p.read_text(encoding="utf-8", errors="replace")
    doc = re.findall(r"^\s*///\s?(.*)$", text, re.M)
    if doc:
        return " ".join(doc[:3])
    tests = re.findall(r"""(?:\btest|testWidgets|group)\(\s*['"]([^'"]+)""", text)
    if tests:
        return f"{len(tests)} tests, e.g.: " + "; ".join(tests[:3])
    names = re.findall(r"^(?:class|abstract class|enum|mixin)\s+(\w+)", text, re.M)
    return ("Declares " + ", ".join(names[:6])) if names else ""


def what(logical: str, p: Path) -> str:
    if logical in D.WHAT_OVERRIDES:
        return D.WHAT_OVERRIDES[logical]
    s = header(p) or fallback(p) or "(no description in the file)"
    s = s.replace("|", "/")
    return s if len(s) <= 420 else s[:417].rsplit(" ", 1)[0] + " …"


def main() -> None:
    out = [D.INTRO.strip(), ""]
    seen = set()
    total = 0
    for title, prefixes, why, qa in D.SECTIONS:
        files = [f for pre in prefixes for f in logical_files(pre) if f not in seen]
        if not files:
            continue
        seen.update(files)
        out += [f"## {title}", "", f"**Why this part is built this way:** {why}", ""]
        for q, a in qa:
            out.append(f"- **Q:** {q}  \n  **A:** {a}")
        out += ["", "| File | What it does | Why / likely questions |", "|---|---|---|"]
        for lf in files:
            p = resolve(lf)
            w, qas = D.F.get(lf, ("", []))
            cell = w
            for q, a in qas:
                cell += f"<br>**Q:** {q} **A:** {a}"
            if not cell:
                cell = "see the section notes above"
            shown = p.relative_to(ROOT).as_posix()  # actual path in this checkout (working tree or GitHub layout)
            out.append(f"| `{shown}` | {what(lf, p)} | {cell.replace('|', '/')} |")
            total += 1
        out.append("")
    out.append(f"---\n{total} code files listed. Regenerate with `python docs/tools/gen_defense_guide.py`.\n")
    dest = ROOT / "docs" / "DEFENSE_GUIDE.md"
    dest.parent.mkdir(exist_ok=True)
    dest.write_text("\n".join(out), encoding="utf-8")
    missing = [k for k in D.F if k not in seen]
    print(f"{dest}: {total} files")
    if missing:
        print("WARNING: per-file notes for files not found:", missing)


if __name__ == "__main__":
    main()
