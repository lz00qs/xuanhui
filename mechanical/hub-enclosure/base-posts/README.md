# 玄晖控制板外壳 · 底盖螺柱

[方案对比与打印设置](../README.md) · [SOLIDWORKS 装配体](solidworks/xuanhui-hub-base-posts.sldasm)

## 打印与 CAD 文件

| 打印内容 | A1 mini · 0.4 mm 透明 PETG | 通用模型 |
| --- | --- | --- |
| USB-C 端试装件与模拟板 | [试装工程](print/xuanhui-hub-fit-base-posts-m2-a1mini-0p4mm.3mf) | [试装件 3MF](print/xuanhui-hub-fit-base-posts-m2.3mf) |
| 40 × 20 × 10 mm 散热片试装件 | [试配工程](print/xuanhui-hub-fit-base-posts-heat-a1mini-0p4mm.3mf) | [开窗试件 3MF](print/xuanhui-hub-fit-base-posts-heat.3mf) |
| 上盖与底盖 | [整套工程](print/xuanhui-hub-base-posts-a1mini-0p4mm.3mf) | [整套 3MF](print/xuanhui-hub-base-posts-petg.3mf) |

**从顶面拧入底盖**，螺丝头位于上盖。外形 89.1 × 27.6 × 13.2 mm，侧壁与底板标称厚 2.0 mm，顶板厚 1.8 mm，板底净空 1.6 mm。上下盖请选用本目录内的配套零件。

![底盖螺柱装配预览](xuanhui-hub-base-posts.png)

| 零件 | 可编辑模型 | 交换文件 | 打印网格 |
| --- | --- | --- | --- |
| 底盖 | [SLDPRT](solidworks/xuanhui-hub-base-posts-base.sldprt) | [STEP](step/xuanhui-hub-base-posts-base.step) | [STL](print/xuanhui-hub-base-posts-base.stl) |
| 上盖 | [SLDPRT](solidworks/xuanhui-hub-base-posts-lid.sldprt) | [STEP](step/xuanhui-hub-base-posts-lid.step) | [STL](print/xuanhui-hub-base-posts-lid.stl) |

## 结构与装配步骤

- 底盖四个螺柱与相邻两侧壁齐平，内角 R2.4 mm 过渡。沿平行于 PCB 边沿向内方向，Ø1.8 mm 孔壁到角座外侧各有 2.6 mm 材料。仅上盖为拨轮开关（SW2）预留空间。
- 底盖特征“09 散热片开口 40.6×20.6”适配 40 × 20 × 10 mm 散热片（每边留 0.3 mm，中心向 PH 端偏移 15.8 mm、向 拨轮侧偏移 1 mm），仅切穿底板，两侧壁维持 2.0 mm 厚。散热片突出底面约 6.4 mm（不含导热层），金属底面须与焊盘电绝缘。

![底盖内侧的散热片矩形窗、四个齐边角座和 USB-C 缺口](xuanhui-hub-base-posts-inside.png)

1. 准备 4 颗 M2×8 圆柱头内六角螺钉（头径 3.9 mm、头高 2 mm）。上盖通孔 Ø2.4 mm，沉孔 Ø4.6 mm、深 4 mm（含两层 0.2 mm 桥接台阶）；底盖 Ø1.8 mm 盲孔深 2.8 mm、孔底封厚 0.8 mm，直接攻入 PETG。
2. 断电并检查板底引脚高度，将 PCB 元件面朝上置于底盖四角座上，USB-C 对准缺口。
3. 对准拨轮与两端接口合上上盖，使用 1.5 mm 内六角扳手从顶面对角逐步手拧至贴合（保留约 0.2 mm 接缝）。
4. 8 mm 杆长扣除上盖承压面下方 4 mm 与 PCB 1.6 mm，标称旋入 2.4 mm（距孔底 0.4 mm）。**请勿使用 M2×10**，会顶穿盲孔。

## 切片与装配间隙参考

- Bambu Studio 2.9.2 试切参考：整套约 45 分 28 秒（13.40 g）、散热片试装件约 8 分钟（2.30 g）、M2 试装件约 11 分钟（2.34 g）。上盖沉孔两层桥接台阶位于第 21、22 层；第 15 层（Z = 3.0 mm）底孔向壳内截面均穿过 6 道挤出线。螺纹咬合深度 2.4 mm，建议先通过试装件确认抗滑牙手感。
- 装配坐标参考：底盖外底面中心为原点，上盖绕 X 轴翻转 180° 后沿 Z 平移 13.2 mm；原始 PCB STEP 平移 (−147.89, 103.87, 3.645) mm。
- 静态间隙校核显示上下盖与 PCB 无体积干涉。拨轮与上盖最小间隙约 0.42 mm。按 13 × 7 mm USB-C 包胶与 12 × 6.2 mm 灯线插头截面校核，最小间隙分别约 0.40 mm 与 0.25 mm。
