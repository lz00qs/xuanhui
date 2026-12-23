#!/usr/bin/env python3
"""用 KiCad 10 导出 8 串样板的四套生产资料，不改写 PCB 或原理图。"""

import argparse
from collections import Counter, defaultdict
import csv
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from xml.etree import ElementTree
import zipfile


HW = Path(__file__).resolve().parents[1] / "hardware"
MASTER = HW / "xuanhui-bom.xlsx"
# 修订号、铜层数、实装位号数。拼板由三个 Bar 和两个 Plug 组成。
BOARDS = {"hub": ("1.0", 4, 77), "bar": ("2.0", 2, 30),
          "plug": ("1.0", 2, 1), "panelization": ("1.0", 2, 92)}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def cli(*args):
    result = subprocess.run(["kicad-cli", *args], capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)


def read_csv(path):
    with path.open(encoding="utf-8-sig", newline="") as f:
        return list(csv.DictReader(f))


def write_csv(path, rows):
    with path.open("w", encoding="utf-8-sig", newline="") as f:
        csv.writer(f, lineterminator="\n").writerows(rows)


def check_design(module, pcb, work, review):
    drc = work / "drc.json"
    options = []
    if module != "panelization":
        erc = work / "erc.json"
        cli("sch", "erc", "--severity-error", "--format", "json", "-o", erc,
            "--exit-code-violations", pcb.with_suffix(".kicad_sch"))
        options.append("--schematic-parity")
    cli("pcb", "drc", "--refill-zones", *options, "--format", "json", "-o", drc, pcb)
    report = json.loads(drc.read_text(encoding="utf-8"))
    require(not report["unconnected_items"] and not report["schematic_parity"],
            f"{module} 有未连接或原理图不一致项，请在 KiCad 中复核")
    errors = [v for v in report["violations"] if v["severity"] == "error"]
    if errors:
        # 仅显式复核时允许导出待处理的间距问题，不改变 KiCad 的判定。
        limits = {"hub": {"copper_edge_clearance": 4, "hole_clearance": 5},
                  "plug": {"copper_edge_clearance": 2},
                  "panelization": {"copper_edge_clearance": 4}}
        counts = Counter(v["type"] for v in errors)
        print(f"{module} DRC 错误 {dict(counts)}")
        for v in errors:
            print("  ", v["description"], *[i["description"] for i in v["items"]])
        require(review and all(n <= limits.get(module, {}).get(k, 0) for k, n in counts.items()),
                f"{module} 未通过 DRC，已停止导出。工艺复核见 docs/verification.md")
        print(f"警告：{module} 导出仅用于工艺复核，勿直接下单")


def assembly(module, pcb, work, out, parts):
    pos = work / "pos.csv"
    cli("pcb", "export", "pos", "--format", "csv", "--units", "mm", "--exclude-dnp",
        "-o", pos, pcb)
    rows = read_csv(pos)
    placed = {r["Ref"]: (r["Val"], r["Package"]) for r in rows}
    require(len(placed) == len(rows) == BOARDS[module][2], f"{module} 实装位号重复或数量有变")
    if module != "panelization":
        sch = work / "sch.csv"
        cli("sch", "export", "bom", "--exclude-dnp", "--fields", "Reference,Value,Footprint",
            "--labels", "Ref,Val,Package", "-o", sch, pcb.with_suffix(".kicad_sch"))
        source = {r["Ref"]: (r["Val"], r["Package"].split(":")[-1]) for r in read_csv(sch)}
        require(source == placed, f"{module} 原理图 BOM 与 PCB 贴装位号、值或封装不同")
    if module == "hub":
        require(not {"R1", "R3", "AE1", "TP1", "TP2", "TP3"}.intersection(placed), "Hub 含不贴装项")
        expected = {"R2": "0Ω", "R4": "4.7K", "R19": "261K", "R20": "10K",
                    "Q1": "AO3400", "U2": "TS3USB221ARSER"}
        expected.update(dict.fromkeys("C2 C6 C8 C14 C15 C16 C18 C24 C30 C32 C33 C35 C37".split(), "100nF 50V"))
        expected.update(C9="15pF 50V", C12="15pF 50V", C22="10nF 50V",
                        C27="56nF 50V", C29="1nF 50V", C31="22nF 50V")
        for ref, val in expected.items():
            require(placed[ref][0] == val, f"{ref} 不符合 8 串样板装配表")
    if module == "bar":
        for i in range(1, 31):
            require(placed[f"D{i}"][0] == ("2700K" if i % 2 else "5000K"), f"Bar D{i} 色温有误")

    groups = defaultdict(list)
    cpl = [["Designator", "Mid X", "Mid Y", "Rotation", "Layer"]]
    for r in rows:
        ref = r["Ref"]
        groups[placed[ref]].append(ref)
        require(r["Side"] == "top", f"{ref} 不在顶层，请检查底层坐标和旋转约定")
        cpl.append([ref, r["PosX"], r["PosY"], float(r["Rot"]) % 360, r["Side"]])
    bom = [["Designator", "Footprint", "Quantity", "Value", "LCSC Part #"]]
    for (value, package), refs in groups.items():
        code = parts.get((value, package), {}).get("LCSC Part #", "")
        bom.append([", ".join(refs), package, len(refs), value, code])
    write_csv(out("bom"), bom)
    write_csv(out("cpl"), cpl)
    counts = Counter(ref.split("_")[0] for ref in placed)
    write_csv(out("designators"), [[f"{ref}:{n}"] for ref, n in counts.items()])
    print(f"{module}  {len(groups)} 种物料，{len(placed)} 个贴装位号")
    return placed


def excel_bom():
    """只读核对 Excel 中的装配数据，不依赖本机安装 Excel，不改写单价。"""
    def cell_text(cell, strings):
        kind = cell.get("t")
        if kind == "inlineStr":
            return "".join(cell.find("{*}is").itertext())
        value = cell.findtext("{*}v", default="")
        return strings[int(value)] if kind == "s" else value

    with zipfile.ZipFile(MASTER) as book:
        strings = []
        if "xl/sharedStrings.xml" in book.namelist():
            strings = ["".join(s.itertext()) for s in ElementTree.fromstring(book.read("xl/sharedStrings.xml"))]
        rels = ElementTree.fromstring(book.read("xl/_rels/workbook.xml.rels"))
        paths = {r.get("Id"): r.get("Target") for r in rels}
        tabs = ElementTree.fromstring(book.read("xl/workbook.xml")).findall(".//{*}sheet")
        for tab in tabs:
            module = tab.get("name").lower()
            if module not in ("hub", "bar", "plug"):
                continue
            target = paths[tab.attrib["{http://schemas.openxmlformats.org/officeDocument/2006/relationships}id"]]
            sheet = ElementTree.fromstring(book.read(target[1:] if target.startswith("/") else "xl/" + target))
            columns = {}
            for row in sheet.findall(".//{*}sheetData/{*}row"):
                cells = {c.get("r").rstrip("0123456789"): cell_text(c, strings) for c in row.findall("{*}c")}
                if "位号" in cells.values():
                    columns = {v: k for k, v in cells.items()}
                    continue
                if not columns or not cells.get(columns["位号"]):
                    continue
                board, refs, qty, value, package, code = (
                    cells.get(columns[k], "") for k in ("模块", "位号", "单板用量", "元件值", "封装", "立创编号"))
                require(board.lower() == module, f"{tab.get('name')} 表中的 {refs} 模块错误")
                yield module, tuple(sorted(r.strip() for r in refs.split(","))), float(qty), value, package, code


def check_master_bom(work, boards, parts):
    """采购表按单板分组核对，拼板不重复计入。"""
    netlist = work / "hub.xml"
    cli("sch", "export", "netlist", "--format", "kicadxml", "-o", netlist,
        HW / "xuanhui-hub/xuanhui-hub.kicad_sch")
    components = {c.get("ref"): c for c in ElementTree.parse(netlist).findall(".//components/comp")}
    dnp = {r: c for r, c in components.items() if c.find("property[@name='dnp']") is not None}
    require(set(dnp) == {"R1", "R3"}, "Hub 不装件清单有变")
    rows = []
    for module in ("hub", "bar", "plug"):
        groups = defaultdict(list)
        for ref, key in boards[module].items():
            groups[key].append(ref)
        for (value, package), refs in groups.items():
            part = parts.get((value, package), {})
            brand, mpn, code = (part.get(k, "") for k in ("Manufacturer", "MPN", "LCSC Part #"))
            if module == "hub":
                for ref in refs:
                    if ref.startswith(("R", "C", "L")):
                        fields = {f.get("name"): f.text for f in components[ref].findall("fields/field")}
                        require(code and (mpn, brand, code) == tuple(fields.get(k) for k in ("PN", "Manufacturer", "LCSC")),
                                f"{ref} 原理图与 parts.csv 的采购信息不一致")
            rows.append((module, tuple(sorted(refs)), len(refs), value, package, code))
    for ref, component in sorted(dnp.items()):
        rows.append(("hub", (ref,), 0, component.findtext("value"),
                     component.findtext("footprint").split(":")[-1], ""))
    expected, found = Counter(rows), Counter(excel_bom())
    require(expected == found, f"{MASTER.name} 与装配数据不符，请同步 Excel。"
                               f"应有 {list(expected - found)}，多出 {list(found - expected)}")
    print(f"Excel 采购 BOM 核对通过，共 {len(rows)} 行（含不装件）")


def export(module, work, output, parts, review):
    name = f"xuanhui-{module}"
    rev, layers, _ = BOARDS[module]
    pcb = HW / name / f"{name}.kicad_pcb"
    header = pcb.read_text(encoding="utf-8").split("(pcbplotparams", 1)[0]
    require(f'(rev "{rev}")' in header, f"{name} 修订号有变")
    copper = ["F.Cu", "B.Cu"] if layers == 2 else ["F.Cu", "In1.Cu", "In2.Cu", "B.Cu"]
    enabled = re.findall(r'\(\d+\s+"([^"]+\.Cu)"', header)
    stackup = re.findall(r'\(layer\s+"([^"]+\.Cu)"', header)
    require(enabled == stackup == copper, f"{name} 铜层表或叠层不符合 {layers} 层配置")
    for ext in (".kicad_pro", ".kicad_dru"):
        require(pcb.with_suffix(ext).is_file(), f"{name} 缺少 {ext} 设计规则")
    work.mkdir()
    output.mkdir()

    def out(kind, ext="csv"):
        return output / f"{name}-{kind}-r{rev}.{ext}"

    check_design(module, pcb, work, review)
    placed = assembly(module, pcb, work, out, parts)
    cli("pcb", "export", "ipcd356", "-o", out("netlist", "ipc"), pcb)
    plots = work / "gerbers"
    plots.mkdir()
    stack = copper + ["F.Mask", "B.Mask", "F.SilkS", "B.SilkS", "F.Paste", "B.Paste", "Edge.Cuts"]
    cli("pcb", "export", "gerbers", "--no-x2", "--subtract-soldermask", "--check-zones",
        "--layers", ",".join(stack), "-o", plots, pcb)
    cli("pcb", "export", "drill", "--excellon-separate-th", "--excellon-oval-format", "route",
        "--generate-map", "--map-format", "gerberx2", "-o", plots, pcb)
    paste = (plots / f"{name}-F_Paste.gtp").read_text(encoding="utf-8")
    require(set(re.findall(r"TO\.C,([^*]+)\*", paste)) == placed.keys(),
            f"{name} 钢网与贴片位号不一致")
    files = sorted(f for f in plots.iterdir() if f.suffix != ".gbrjob")
    extensions = {".gtl", ".gbl", ".gts", ".gbs", ".gto", ".gbo", ".gtp", ".gbp", ".gm1"}
    if layers == 4:
        extensions.update({".g1", ".g2"})
    require(Counter(f.suffix for f in files) == Counter([*extensions, ".drl", ".drl", ".gbr", ".gbr"]),
            f"{name} Gerber 或钻孔文件不齐")
    with zipfile.ZipFile(out("gerber", "zip"), "w", compression=zipfile.ZIP_DEFLATED) as z:
        for f in files:
            z.write(f, f.name)
    return placed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=HW, help="目标根目录，默认覆盖 hardware 下同名生产文件")
    parser.add_argument("--review", action="store_true", help="仅为工艺复核导出允许范围内的间距错误板")
    args = parser.parse_args()
    parts = {}
    for row in read_csv(HW / "parts.csv"):
        key = row["Value"], row["Package"]
        code = row["LCSC Part #"]
        # 自购件可按具体型号核价，贴片 BOM 的立创编号仍须留空。
        manual = not code and row["MPN"] and re.fullmatch(
            r"https://item\.taobao\.com/item\.htm\?id=[0-9]+", row["Source"])
        require(key not in parts and (manual or re.fullmatch("C[0-9]+", code)), f"料号表错误 {key}")
        parts[key] = row
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        boards = {m: export(m, root / m, root / f"out-{m}", parts, args.review) for m in BOARDS}
        panel = {ref + suffix: item for m, suffixes in (("bar", ("", "_2", "_3")), ("plug", ("", "_2")))
                 for suffix in suffixes for ref, item in boards[m].items()}
        require(panel == boards["panelization"], "拼板与单板物料不一致")
        require(parts.keys() <= {item for board in boards.values() for item in board.values()}, "料号表有失配项")
        check_master_bom(root, boards, parts)
        for m in BOARDS:
            target = args.output / f"xuanhui-{m}" / "production"
            target.mkdir(parents=True, exist_ok=True)
            for f in (root / f"out-{m}").iterdir():
                shutil.copyfile(f, target / f.name)
        if args.output.resolve() != HW.resolve():
            shutil.copyfile(MASTER, args.output / MASTER.name)


if __name__ == "__main__":
    main()
