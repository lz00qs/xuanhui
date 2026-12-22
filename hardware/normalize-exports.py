#!/usr/bin/env python3
"""统一 KiCad Fabrication Toolkit 导出的 BOM、CPL、位号表和 IPC 网表文件名。

在插件导出后传入本次生成的 Gerber ZIP 路径。请先备份同修订号的旧文件，
插件会直接写入 ZIP，而本脚本遇到已有的目标文件会停止。
"""

import argparse
from pathlib import Path
import re


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, help="例如 xuanhui-bar-gerber-r2.0.zip")
    archive = parser.parse_args().archive
    match = re.fullmatch(r"(xuanhui-[a-z0-9-]+)-gerber-r([a-z0-9][a-z0-9.-]*)\.zip", archive.name)
    if not match or not archive.is_file():
        parser.error(f"请指定本次导出的 xuanhui-<module>-gerber-r<rev>.zip 文件，收到 {archive}")
    project, rev = match.groups()
    # 插件的 CSV 强制附加后缀，IPC 则始终叫 netlist.ipc。
    names = {
        f"{archive.stem}_bom.csv": f"{project}-bom-r{rev}.csv",
        f"{archive.stem}_positions.csv": f"{project}-cpl-r{rev}.csv",
        f"{archive.stem}_designators.csv": f"{project}-designators-r{rev}.csv",
        "netlist.ipc": f"{project}-netlist-r{rev}.ipc",
    }
    paths = [(archive.with_name(src), archive.with_name(dst)) for src, dst in names.items()]
    for src, dst in paths:
        if not src.is_file():
            parser.error(f"缺少导出文件 {src}")
        if dst.exists() or dst.is_symlink():
            parser.error(f"目标文件已存在，请先备份并移走 {dst}")
    # 同一目录内可能有多份 Gerber，避免把其他工程的无前缀网表一并改名。
    with archive.with_name("netlist.ipc").open("rb") as netlist:
        if netlist.readline().split() != [b"P", b"JOB", project.encode()]:
            parser.error(f"netlist.ipc 的 JOB 与 {project} 不匹配")
    for src, dst in paths:
        src.rename(dst)
        print(f"{src.name} -> {dst.name}")


if __name__ == "__main__":
    main()
