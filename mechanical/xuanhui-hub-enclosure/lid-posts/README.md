# 玄晖控制板外壳 · 上盖螺柱

[方案对照与打印设置](../README.md) · [SOLIDWORKS 装配体](solidworks/xuanhui-hub-lid-posts.sldasm)

| 打印内容 | A1 mini · 0.4 mm 透明 PETG | 通用模型 |
| --- | --- | --- |
| USB-C 端试装件与模拟板 | [试装工程](3mf/xuanhui-hub-fit-lid-posts-m2-a1mini-0p4mm.3mf) | [试装件 3MF](3mf/xuanhui-hub-fit-lid-posts-m2.3mf) |
| 40 × 20 × 10 mm 散热片试装件 | [试配工程](3mf/xuanhui-hub-fit-lid-posts-heat-a1mini-0p4mm.3mf) | [开窗试件 3MF](3mf/xuanhui-hub-fit-lid-posts-heat.3mf) |
| 上盖与底盖 | [整套工程](3mf/xuanhui-hub-lid-posts-a1mini-0p4mm.3mf) | [整套 3MF](3mf/xuanhui-hub-lid-posts-petg.3mf) |

**从底面拧入上盖**，螺丝头在底盖。外形 89.1 × 27.6 × 14.2 mm，侧壁厚 1.76 mm。上下盖请选用本目录中的配套零件。

![上盖螺柱装配预览](xuanhui-hub-lid-posts.png)

| 零件 | 可编辑模型 | 交换文件 | 打印网格 |
| --- | --- | --- | --- |
| 底盖 | [SLDPRT](solidworks/xuanhui-hub-lid-posts-base.sldprt) | [STEP](step/xuanhui-hub-lid-posts-base.step) | [STL](stl/xuanhui-hub-lid-posts-base.stl) |
| 上盖 | [SLDPRT](solidworks/xuanhui-hub-lid-posts-lid.sldprt) | [STEP](step/xuanhui-hub-lid-posts-lid.step) | [STL](stl/xuanhui-hub-lid-posts-lid.stl) |

## 结构与装配

两盖贴床边均为 0.6 mm × 45° 倒角，接缝边均为 0.4 mm × 45° 倒角。整套和试装工程都使用 0.20 mm 层高、0.05 mm 象脚补偿，关闭支撑。

底盖四个支座从底板内面（Z = 1.8 mm）连续延伸到 PCB 支撑面（Z = 4.2 mm），沿两侧内壁填平，朝壳内的转角为 R2.4 mm。原先顶部高 0.6 mm 的独立圆台已并入角座。沿长边向壳内测量，Ø2.4 mm 通孔边至角座边有 2.30 mm 材料，Ø4.6 mm 沉孔边至角座边有 1.20 mm。USB-C 开口保留原来的让位。

底盖特征“13 散热片开口 40.6×20.6”适配 40 × 20 × 10 mm 散热片，每边留 0.3 mm。窗口中心从底盖中心向 PH 端偏移 15.8 mm，向 SW2 侧偏移 1 mm。散热片贴在 U7 和 U5、U6 背面，露出底面约 5.8 mm，另加导热层厚度。金属底面应与测试焊盘绝缘，装好后请实测 Wi-Fi 表现，详见[散热片装配说明](../README.md)。

![底盖内侧的散热片矩形窗、四个齐边支座和左侧 USB-C 开口](xuanhui-hub-lid-posts-base-inside.png)

上盖四个螺柱沿两侧内壁填平，形成齐边角座。朝壳内的转角为 R2.4 mm，角座端面压在 PCB 上。SW2 侧仅在靠近开关的高度局部削平，根部保留 R0.4 mm 过渡。USB-C 端的试装件同时包含完整角座和 SW2 避让角座。

![上盖内侧的四个齐边角座，左下角为 SW2 避让处](xuanhui-hub-lid-posts-inside.png)

下表从 Ø1.8 mm 孔壁向壳内测量。挤出线数取自 A1 mini 工程第 39 层（Z = 7.8 mm），指截面穿过的线数。

| 位置 | 沿长边向内 | 沿短边向内 |
| --- | --- | --- |
| USB-C 端，远离 SW2 | 2.60 mm，6 道 | 2.60 mm，6 道 |
| USB-C 端，靠 SW2 | 避让面 1.10 mm，2 道 | 2.60 mm，6 道 |
| PH 接口端，两个角座 | 2.60 mm，6 道 | 靠接口侧 2.10 mm，5 道 |

SW2 侧角座在第 22 层（Z = 4.4 mm）沿两个方向均有 2.60 mm、6 道挤出线。PH 接口侧留有约 0.50 mm 的静态间隙。

1. 准备 4 颗 M2×8 圆柱头内六角螺钉，头径不大于 4 mm，头高不大于 2 mm。底盖通孔 Ø2.4 mm，沉孔 Ø4.6 mm、深 2.4 mm，带两层桥接台阶。上盖 Ø1.8 mm 盲孔深 6 mm，直接拧入 PETG。
2. 断电后将 PCB 元件面朝上放到底盖四个支座上，USB-C 对准缺口。合上上盖，从底盖穿过 PCB，对角逐步手拧到贴合。
3. 按 1.6 mm 板厚，螺钉旋入约 4.6 mm。确认螺丝头低于底面，壳体接缝约 0.2 mm，检查 SW2 拨动及回弹。

## 改名前的验证记录

以下数据用于复验。按[装配说明](../README.md#pcb-与装配)重连本目录上下盖并核对内嵌板卡后，重新检查间隙和干涉。试切结果尚待实物试打验证。

三份 A1 mini 工程只对底盖设置了就近接缝、Arachne 墙过渡角 30°，并关闭顶面单层墙。请在 Bambu Studio 里选择“打开为工程”以保留这些设置。通用 3MF 和 STL 只包含几何，按默认参数重新切片可能产生更多短距离空驶。

Bambu Studio 2.9.2 试切，整套约 44 分 21 秒、13.46 g，散热片试装件约 7 分 58 秒、2.26 g，M2 试装件约 11 分 8 秒、2.51 g。就近接缝可能让透明外壁的接缝点更分散。

底盖沉孔的两层桥接台阶位于第 13、14 层。第 19 层（Z = 3.8 mm）从四个通孔中心沿长边向壳内取截面，每处均穿过 6 道挤出线。试装时检查螺丝头能否坐平、SW2 避让面在拧紧后有无发白或开裂。实际锁紧强度需试打确认。

底盖外底面中心为原点，上盖绕 X 轴翻转 180° 后沿 Z 平移 14.2 mm。原始 PCB STEP 平移 (−147.89, 103.87, 4.245) mm。上下盖与板卡静态检查未发现体积干涉。SW2 最小间隙约 0.42 mm。按 13 × 7 mm USB-C 包胶和 12 × 6.2 mm 灯线插头截面检查，最小间隙分别约 0.37 和 0.35 mm。
