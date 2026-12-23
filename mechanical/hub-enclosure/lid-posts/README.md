# 玄晖控制板外壳 · 上盖螺柱

[方案对比与打印设置](../README.md) · [SOLIDWORKS 装配体](solidworks/xuanhui-hub-lid-posts.sldasm)

## 打印与 CAD 文件

| 打印内容 | A1 mini · 0.4 mm 透明 PETG | 通用模型 |
| --- | --- | --- |
| USB-C 端试装件与模拟板 | [试装工程](print/xuanhui-hub-fit-lid-posts-m2-a1mini-0p4mm.3mf) | [试装件 3MF](print/xuanhui-hub-fit-lid-posts-m2.3mf) |
| 40 × 20 × 10 mm 散热片试装件 | [试配工程](print/xuanhui-hub-fit-lid-posts-heat-a1mini-0p4mm.3mf) | [开窗试件 3MF](print/xuanhui-hub-fit-lid-posts-heat.3mf) |
| 上盖与底盖 | [整套工程](print/xuanhui-hub-lid-posts-a1mini-0p4mm.3mf) | [整套 3MF](print/xuanhui-hub-lid-posts-petg.3mf) |

**从底面拧入上盖**，螺丝头位于底盖。外形 89.1 × 27.6 × 14.2 mm，侧壁厚 1.76 mm，顶面无螺钉沉孔。上下盖请选用本目录内的配套零件。

![上盖螺柱装配预览](xuanhui-hub-lid-posts.png)

| 零件 | 可编辑模型 | 交换文件 | 打印网格 |
| --- | --- | --- | --- |
| 底盖 | [SLDPRT](solidworks/xuanhui-hub-lid-posts-base.sldprt) | [STEP](step/xuanhui-hub-lid-posts-base.step) | [STL](print/xuanhui-hub-lid-posts-base.stl) |
| 上盖 | [SLDPRT](solidworks/xuanhui-hub-lid-posts-lid.sldprt) | [STEP](step/xuanhui-hub-lid-posts-lid.step) | [STL](print/xuanhui-hub-lid-posts-lid.stl) |

## 结构与装配步骤

- 底盖四个支座从底板内面（Z = 1.8 mm）连续延伸至 PCB 支撑面（Z = 4.2 mm）并与侧壁齐平，内角 R2.4 mm 过渡；沿长边向壳内 Ø2.4 mm 通孔边至角座边留 2.30 mm、Ø4.6 mm 沉孔边至角座边留 1.20 mm。
- 底盖特征“13 散热片开口 40.6×20.6”适配 40 × 20 × 10 mm 散热片（每边留 0.3 mm，中心向 PH 端偏移 15.8 mm、向 SW2 侧偏移 1 mm），散热片突出底面约 5.8 mm（不含导热层），金属底面须与焊盘电绝缘。

![底盖内侧的散热片矩形窗、四个齐边支座和左侧 USB-C 开口](xuanhui-hub-lid-posts-base-inside.png)

- 上盖四个螺柱形成齐边角座压在 PCB 上，SW2 侧仅在靠近开关高度处局部削平（根部 R0.4 mm 过渡）；USB-C 端 M2 试装件同时包含完整角座与 SW2 避让角座。

![上盖内侧的四个齐边角座，左下角为 SW2 避让处](xuanhui-hub-lid-posts-inside.png)

下表为从 Ø1.8 mm 孔壁向壳内测量的肉厚与参考挤出线数（取自 A1 mini 工程第 39 层，Z = 7.8 mm）：

| 位置 | 沿长边向内 | 沿短边向内 |
| --- | --- | --- |
| USB-C 端，远离 SW2 | 2.60 mm（6 道） | 2.60 mm（6 道） |
| USB-C 端，靠 SW2 | 避让面 1.10 mm（2 道） | 2.60 mm（6 道） |
| PH 接口端，两个角座 | 2.60 mm（6 道） | 靠接口侧 2.10 mm（5 道） |

1. 准备 4 颗 M2×8 圆柱头内六角螺钉（头径 ≤4 mm、头高 ≤2 mm）。底盖通孔 Ø2.4 mm、沉孔 Ø4.6 mm 深 2.4 mm（带两层桥接台阶）；上盖 Ø1.8 mm 盲孔深 6 mm，直接攻入 PETG。
2. 断电后将 PCB 元件面朝上放至底盖四个支座上并对齐 USB-C 缺口，合上上盖。
3. 从底面穿过 PCB 对角逐步手拧至贴合（按 1.6 mm 板厚标称旋入约 4.6 mm），确认螺钉头低于底面、接缝约 0.2 mm，并检查 SW2 手感与回弹。

## 切片与装配间隙参考

- 三份 A1 mini 工程已针对底盖设置就近接缝、Arachne 墙过渡角 30° 并关闭顶面单层墙，建议在 Bambu Studio 中“打开为工程”保留参数。
- Bambu Studio 2.9.2 试切参考：整套约 44 分 21 秒（13.46 g）、散热片试装件约 7 分 58 秒（2.26 g）、M2 试装件约 11 分 8 秒（2.51 g）。底盖沉孔两层桥接台阶位于第 13、14 层，第 19 层（Z = 3.8 mm）四处通孔沿长边向壳内均穿过 6 道挤出线。
- 装配坐标参考：底盖外底面中心为原点，上盖绕 X 轴翻转 180° 后沿 Z 平移 14.2 mm；原始 PCB STEP 平移 (−147.89, 103.87, 4.245) mm。
- 静态间隙校核：上下盖与 PCB 无体积干涉；SW2 最小间隙约 0.42 mm；PH 接口侧留约 0.50 mm；按 13 × 7 mm USB-C 包胶与 12 × 6.2 mm 灯线插头截面校核，最小间隙分别约 0.37 mm 与 0.35 mm。
