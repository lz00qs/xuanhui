# Aureveil Light 机械装配

用 SOLIDWORKS 打开 [总装](aureveil-light.SLDASM)。铝型材和堵头在 `parts/`，插头板单独保存在 [plug 子装配体](assemblies/plug.SLDASM)。

## 更新插头板

1. 沿用 KiCad 导出的原点、轴向和单位，覆盖 [aureveil-light-plug.step](../hardware/aureveil-light-plug/aureveil-light-plug.step)。工程内只保留这一份输入文件。
2. 打开 `assemblies/plug.SLDASM`，检查 STEP 链接，按更新提示重新加载。确认板和连接器齐全、方向正确后保存。保留子装配体及其三个基准面。
3. 打开总装，按 `Ctrl+Q` 强制重建，确认总装完全定义，检查连接器与堵头开口及铝型材之间的间隙。

## 插头板定位

STEP 固定在 plug 坐标系内。总装的三条距离配合引用 plug 的基准面，另一侧为铝型材。下表单位为 mm。

| plug 基准面 | 对应位置 | plug 局部坐标 | 总装距离配合 | 间距 |
| --- | --- | --- | --- | ---: |
| 基准面1 | 板背阻焊层外表面 | Z = -0.05 | 距离18 | 2.10 |
| 基准面2 | PCB 上边 | Y = -95.25 | 距离19 | 1.70 |
| 基准面3 | PCB 端边 | X = 151.05 | 距离20 | 0.10 |

这些基准面按建模时的板外形设置。若修改板框、厚度、阻焊层或导出原点，请复核对应的基准面偏移及实际间隙。若只移动了连接器，也要复核开口对齐情况。
