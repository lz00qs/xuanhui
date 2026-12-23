# 玄晖机械结构

本目录包含玄晖灯具的 SOLIDWORKS 整机总装、2611 铝型材相关零件，以及可 3D 打印的桥架与控制板外壳。各独立打印子模块均统一采用 `solidworks/`（可编辑源模型）、`step/`（通用 CAD 交换文件）与 `print/`（`.3mf` / `.stl` 打印文件）三级结构。

复刻 8 串样板时，先核对[整机备料表](../docs/assembly-parts.csv)和[灯板串接、线束及装配顺序](../docs/assembly.md)。

## 目录一览

| 模块 | 入口与文件 | 说明 |
| --- | --- | --- |
| 400 mm 双臂整灯 | [装配说明](lamp-400/README.md) · [SOLIDWORKS 总装](lamp-400/solidworks/xuanhui-lamp-400.SLDASM) · [STEP](lamp-400/step/xuanhui-lamp-400.step) | 两根 400 mm 型材、170° 桥架、右侧 L 形角码、可拖动的 NB-35 双节支架、控制盒与线束 |
| 整机总装与型材零件 | [总装](assembly/xuanhui.sldasm) · [插头板子装配体](assembly/xuanhui-plug.sldasm) · [2611 零件](assembly/parts/) | 2611 铝型材、出线堵头、实心堵头、连接器及插头板装配 |
| 2611 型材 170° 桥架 | [bridge-170/README.md](bridge-170/README.md) | 连接两根 500 mm 2611 铝型材（裸端间距 100 mm），使用 4 颗 M6×6 CM 扁平头螺丝与 4 个 10×10×2 mm 方螺母 |
| Hub 控制板外壳 | [hub-enclosure/README.md](hub-enclosure/README.md) · [上盖螺柱 (14.2 mm)](hub-enclosure/lid-posts/README.md) · [底盖螺柱 (13.2 mm)](hub-enclosure/base-posts/README.md) | 两套独立维护的外壳方案，均使用 4 颗 M2×8 圆柱头内六角螺钉，适配 40 × 20 × 10 mm 底部散热片 |
| NB-35 双节桌夹支架 | [nb-35/README.md](nb-35/README.md) | 可选空间参考模型，接口、承重及转接方式需按实物核对 |

> 请保持本目录及 `hardware/` 下各文件的相对路径不变，避免移动单个零件导致 SOLIDWORKS 装配体引用失效。

## 更新插头板 PCB 模型

1. 从 [Plug PCB 工程](../hardware/xuanhui-plug/xuanhui-plug.kicad_pcb) 导出 STEP（沿用原点、轴向和毫米单位），当前输入文件为 [xuanhui-plug-pcb-r1.0.step](../hardware/xuanhui-plug/xuanhui-plug-pcb-r1.0.step)。
2. 打开 [assembly/xuanhui-plug.sldasm](assembly/xuanhui-plug.sldasm)，更新 STEP 引用并重新加载，确认板框、连接器与方向正确后保存（保留子装配体及其三个基准面）。
3. 打开 [assembly/xuanhui.sldasm](assembly/xuanhui.sldasm)，按 `Ctrl+Q` 强制重建，确认完全定义并检查连接器与堵头开口及铝型材之间的间隙。

## 插头板定位基准

STEP 固定在插头板子装配体坐标系内，总装通过三条距离配合引用子装配体基准面与铝型材定位（单位：mm）：

| 子装配体基准面 | 对应位置 | 子装配体局部坐标 | 总装距离配合 | 间距 |
| --- | --- | --- | --- | ---: |
| 基准面1 | 板背阻焊层外表面 | Z = -0.05 | 距离18 | 2.10 |
| 基准面2 | PCB 上边 | Y = -95.25 | 距离19 | 1.70 |
| 基准面3 | PCB 端边 | X = 151.05 | 距离20 | 0.10 |

若修改板框、板厚、阻焊层或导出原点，请同步复核对应的基准面偏移与实际装配间隙。
