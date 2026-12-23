# 玄晖机械结构

本目录包含双 400 mm 整灯的 SOLIDWORKS 总装、2611 铝型材基础零件，以及可 3D 打印的 170° 桥架与 Hub 控制板外壳。各独立打印模块均采用 `solidworks/`（源文件）、`step/`（通用 CAD 交换文件）与 `print/`（`.3mf` / `.stl` 打印文件）三级结构。

整机备料与接线见 [xuanhui-bom.xlsx](../hardware/xuanhui-bom.xlsx) 与[装配与接线指南](../docs/assembly.md)。

## 目录一览

| 模块 | 入口文件 | 说明 |
| --- | --- | --- |
| **双 400 mm 整灯总装** | [说明](lamp-400/README.md) · [SOLIDWORKS](lamp-400/solidworks/xuanhui-lamp-400.SLDASM) · [STEP](lamp-400/step/xuanhui-lamp-400.step) | 成品总装：双 400 mm 2611 型材、170° 桥架、32×65 L 形角码、NB-35 支架、控制盒与线束 |
| **2611 型材 170° 桥架** | [打印与安装说明](bridge-170/README.md) | 3D 打印桥架与单孔试装件，配 4 颗 M6×6 CM 扁平头螺丝与 4 颗 10×10×2 mm 方螺母 |
| **Hub 控制板外壳** | [方案对比与打印说明](hub-enclosure/README.md) | 提供上盖螺柱（`lid-posts`，整灯推荐）与底盖螺柱（`base-posts`）两套方案，配 4 颗 M2×8 螺钉与底部散热开窗 |
| **NB-35 双节桌夹支架** | [说明](nb-35/README.md) · [SOLIDWORKS](nb-35/solidworks/nb-35.sldasm) · [STEP](nb-35/step/nb-35.step) | 双 350 mm 悬臂空间参考模型，末端 1/4″-20 UNC 外螺纹 |
| **2611 基础零件库** | [总装](assembly/xuanhui.sldasm) · [插头板子装配](assembly/xuanhui-plug.sldasm) · [零件](assembly/parts/) | 2611 铝型材、出线堵头、实心堵头与 Plug 定位子装配体（被总装引用） |

> 请保持 `mechanical/` 与 `hardware/` 下文件的相对路径不变，避免移动单个文件导致 SOLIDWORKS 装配体引用失效。

## 更新插头板 PCB 模型（二次修改参考）

若修改了 Plug PCB 外形并重新从 [xuanhui-plug.kicad_pcb](../hardware/xuanhui-plug/xuanhui-plug.kicad_pcb) 导出 STEP（覆盖 [xuanhui-plug-pcb-r1.0.step](../hardware/xuanhui-plug/xuanhui-plug-pcb-r1.0.step)，保持原原点与毫米单位）：

1. 打开 [assembly/xuanhui-plug.sldasm](assembly/xuanhui-plug.sldasm)，重新加载 STEP 引用并核对板框与方向（保留三个基准面）。
2. 打开 [assembly/xuanhui.sldasm](assembly/xuanhui.sldasm) 或 [xuanhui-lamp-400.SLDASM](lamp-400/solidworks/xuanhui-lamp-400.SLDASM)，按 `Ctrl+Q` 强制重建并检查堵头与连接器间隙。

插头板子装配体基准面与总装距离配合（单位 mm）：

| 基准面 | 对应位置 | 局部坐标 | 总装配合 | 间距 |
| --- | --- | --- | --- | ---: |
| 基准面1 | 板背阻焊外表面 | Z = −0.05 | 距离18 | 2.10 |
| 基准面2 | PCB 上边 | Y = −95.25 | 距离19 | 1.70 |
| 基准面3 | PCB 端边 | X = 151.05 | 距离20 | 0.10 |
