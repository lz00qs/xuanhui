# 玄晖控制板外壳 · 底盖螺柱

[方案对照与打印设置](../README.md) · [SOLIDWORKS 装配体](solidworks/xuanhui-hub-base-posts.sldasm)

| 打印内容 | A1 mini · 0.4 mm 透明 PETG | 通用模型 |
| --- | --- | --- |
| USB-C 端试装件与模拟板 | [试装工程](3mf/xuanhui-hub-fit-base-posts-m2-a1mini-0p4mm.3mf) | [试装件 3MF](3mf/xuanhui-hub-fit-base-posts-m2.3mf) |
| 40 × 20 × 10 mm 散热片试装件 | [试配工程](3mf/xuanhui-hub-fit-base-posts-heat-a1mini-0p4mm.3mf) | [开窗试件 3MF](3mf/xuanhui-hub-fit-base-posts-heat.3mf) |
| 上盖与底盖 | [整套工程](3mf/xuanhui-hub-base-posts-a1mini-0p4mm.3mf) | [整套 3MF](3mf/xuanhui-hub-base-posts-petg.3mf) |

**从顶面拧入底盖**，螺丝头在上盖。外形 89.1 × 27.6 × 13.2 mm，侧壁和底板标称厚 2.0 mm，顶板厚 1.8 mm，板底净空 1.6 mm。上下盖请选用本目录中的配套零件。

![底盖螺柱装配预览](xuanhui-hub-base-posts.png)

| 零件 | 可编辑模型 | 交换文件 | 打印网格 |
| --- | --- | --- | --- |
| 底盖 | [SLDPRT](solidworks/xuanhui-hub-base-posts-base.sldprt) | [STEP](step/xuanhui-hub-base-posts-base.step) | [STL](stl/xuanhui-hub-base-posts-base.stl) |
| 上盖 | [SLDPRT](solidworks/xuanhui-hub-base-posts-lid.sldprt) | [STEP](step/xuanhui-hub-base-posts-lid.step) | [STL](stl/xuanhui-hub-base-posts-lid.stl) |

## 结构与装配

两盖贴床边均为 0.6 mm × 45° 倒角，接缝边均为 0.4 mm × 45° 倒角。整套和试装工程都使用 0.20 mm 层高、0.05 mm 象脚补偿，关闭支撑。

底盖四个螺柱与相邻两面侧壁齐平，内角用 R2.4 mm 圆弧过渡。沿平行于 PCB 边沿的两个向内方向，从 Ø1.8 mm 孔壁到角座外侧各有 2.6 mm 材料。SW2 仅在上盖让位。

底盖特征“09 散热片开口 40.6×20.6”适配 40 × 20 × 10 mm 散热片，每边留 0.3 mm。窗口中心从底盖中心向 PH 端偏移 15.8 mm，向 SW2 侧偏移 1 mm。开窗只切穿底板，两侧壁保持 2.0 mm 厚。散热片贴在 U7 和 U5、U6 背面，露出底面约 6.4 mm，另加导热层厚度。金属底面应与测试焊盘绝缘，装好后请实测 Wi-Fi 表现，详见[散热片装配说明](../README.md)。

![底盖内侧的散热片矩形窗、四个齐边角座和 USB-C 缺口](xuanhui-hub-base-posts-inside.png)

1. 准备 4 颗 M2×8 圆柱头内六角螺钉，按头径 3.9 mm、头高 2 mm 复核。上盖通孔 Ø2.4 mm，沉孔 Ø4.6 mm、深 4 mm，带两层 0.2 mm 桥接台阶。底盖 Ø1.8 mm 盲孔深 2.8 mm，孔底封厚 0.8 mm，直接拧入 PETG。
2. 断电后检查板底焊点和引脚高度。将 PCB 元件面朝上放在底盖四个角座上，USB-C 对准缺口。对准 SW2 和两个接口合盖，用 1.5 mm 内六角扳手从顶面对角逐步手拧到贴合。
3. 螺钉头顶低于顶面 2 mm，壳体接缝约 0.2 mm。8 mm 杆长扣除上盖承压面下方的 4 mm 和 PCB 的 1.6 mm，标称旋入 2.4 mm，距孔底 0.4 mm。**请勿用 M2×10**，会超出盲孔深度 1.6 mm。

## 改名前的验证记录

以下数据用于复验。按[装配说明](../README.md#pcb-与装配)重连本目录上下盖并核对内嵌板卡后，重新检查间隙和干涉。试切结果尚待实物试打验证。

Bambu Studio 2.9.2 试切，整套约 45 分 28 秒、13.40 g，散热片试装件约 8 分钟、2.30 g，M2 试装件约 11 分钟、2.34 g。上盖沉孔的两层桥接台阶位于第 21、22 层。示例切片第 15 层（Z = 3.0 mm），沿四个底孔中心向壳内平行于长边取截面，每处都穿过 6 道挤出线。上盖靠 SW2 的过孔避让边和靠 PH 接口的沉孔侧壁局部仍只有 2 道线，这两处不承担螺纹咬合。螺纹咬合深度为 2.4 mm，抗滑牙能力需试打确认。

底盖外底面中心为原点，上盖绕 X 轴翻转 180° 后沿 Z 平移 13.2 mm。原始 PCB STEP 平移 (−147.89, 103.87, 3.645) mm。上下盖与 PCB 逐个实体做静态检查，未发现体积干涉。SW2 与上盖最近约 0.42 mm。按 13 × 7 mm USB-C 包胶和 12 × 6.2 mm 灯线插头截面检查，最小间隙分别约 0.40 和 0.25 mm。另用 Ø3.9 × 2 mm 杯头和 Ø2 × 8 mm 螺杆包络复核了四处孔位。
