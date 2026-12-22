# 玄晖机械装配

用 SOLIDWORKS 打开[总装](xuanhui.sldasm)。2611 系列零件包括[铝型材](parts/xuanhui-bar-2611-rail.sldprt)、[出线堵头](parts/xuanhui-bar-2611-end-cap-cable.sldprt)、[实心堵头](parts/xuanhui-bar-2611-end-cap-solid.sldprt)和[连接器](parts/xuanhui-bar-2611-connector.sldprt)。插头板单独保存在[插头板子装配体](assemblies/xuanhui-plug.sldasm)。

**改名后的首次装配检查**　仓内原生模型、STEP 和打印文件只改了路径，尚未在 SOLIDWORKS 中重连或重新导出。先按下文检查插头板，再打开总装，把缺失引用指向本仓库中的相应零件。重建后检查配合与干涉，保存并重新打开，确认没有继续引用旧目录中的副本。

## 2611 型材 170° 桥架

[桥架与试装件](xuanhui-bridge-170/README.md)连接两根 500 mm 型材，裸端间隔 100 mm。主件按 A1 mini 热床对角线侧放，使用 4 颗 M6×6 CM 扁平头内六角螺丝和 4 个 10×10×2 mm 方螺母。

## Hub 控制板外壳

[方案对照与打印说明](xuanhui-hub-enclosure/README.md) · [上盖螺柱，14.2 mm](xuanhui-hub-enclosure/lid-posts/README.md) · [底盖螺柱，13.2 mm](xuanhui-hub-enclosure/base-posts/README.md)

两套外壳按螺柱位置分别维护，均使用 4 颗 M2×8 圆柱头内六角螺钉。请从同一目录选取上下盖和试装件。

## 更新插头板

1. 从[插头板 PCB](../hardware/xuanhui-plug/xuanhui-plug.kicad_pcb) 导出 STEP，沿用原点、轴向和单位。当前输入文件为 [xuanhui-plug-pcb-r1.0.step](../hardware/xuanhui-plug/xuanhui-plug-pcb-r1.0.step)，修订号沿用原理图 1.0。仓内 STEP 仍保留改名前的内部名称，重新导出后请先核对板框和连接器位置。
2. 打开 `assemblies/xuanhui-plug.sldasm`，将 STEP 引用指向上一步确认的文件并重新加载。确认板和连接器齐全、方向正确后保存。保留子装配体及其三个基准面。
3. 打开总装，按 `Ctrl+Q` 强制重建，确认总装完全定义，检查连接器与堵头开口及铝型材之间的间隙。

## 插头板定位

STEP 固定在插头板子装配体坐标系内。总装的三条距离配合引用子装配体的基准面，另一侧为铝型材。下表单位为 mm。

| 子装配体基准面 | 对应位置 | 子装配体局部坐标 | 总装距离配合 | 间距 |
| --- | --- | --- | --- | ---: |
| 基准面1 | 板背阻焊层外表面 | Z = -0.05 | 距离18 | 2.10 |
| 基准面2 | PCB 上边 | Y = -95.25 | 距离19 | 1.70 |
| 基准面3 | PCB 端边 | X = 151.05 | 距离20 | 0.10 |

这些基准面按建模时的板外形设置。若修改板框、厚度、阻焊层或导出原点，请复核对应的基准面偏移及实际间隙。若只移动了连接器，也要复核开口对齐情况。
