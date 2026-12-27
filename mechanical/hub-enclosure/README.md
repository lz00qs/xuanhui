# Hub 控制板外壳

[返回机械结构总览](../README.md)

整灯选**上盖螺柱版（`lid-posts`）**。两款都适配 84.5 × 23 × 1.6 mm 主控板，用 4 颗 M2×8 螺钉（头径 ≤ 4 mm、头高 ≤ 2 mm）。**上下盖要选同一款。**

## 方案对比

| 方案 | 螺丝拧入方向 | 外形尺寸（长×宽×高） | 标称旋入深度 | 特点与推荐 |
| --- | --- | --- | ---: | --- |
| **上盖螺柱（`lid-posts`，整灯推荐）** | 从底面穿过 PCB 拧入上盖 | 89.1 × 27.6 × 14.2 mm | 4.6 mm | 顶面完整无沉孔、螺纹咬合更牢；角座局部避让拨轮与 PH 接口 |
| **底盖螺柱（`base-posts`）** | 从顶面穿过 PCB 拧入底盖 | 89.1 × 27.6 × 13.2 mm | 2.4 mm | 壳体更薄、底面无沉孔、四角座结构一致；**切勿用 M2×10**（会顶穿盲孔） |

| 上盖螺柱方案（`lid-posts`） | 底盖螺柱方案（`base-posts`） |
| --- | --- |
| ![上盖螺柱装配预览](lid-posts/xuanhui-hub-lid-posts.png) | ![底盖螺柱装配预览](base-posts/xuanhui-hub-base-posts.png) |

## 下载模型

通用打印机选「整套 3MF」。A1 mini 用户可在 Bambu Studio 中将预设 3MF 打开为工程。导入 STL 时单位选毫米。建议先打印螺钉和散热片试装件。

### 上盖螺柱（`lid-posts`，推荐）

| 项目 | A1 mini 打印工程 | 通用模型 | CAD 源文件 |
| --- | --- | --- | --- |
| 整套上下盖 | [3MF 工程](lid-posts/print/xuanhui-hub-lid-posts-a1mini-0p4mm.3mf) | [整套 3MF](lid-posts/print/xuanhui-hub-lid-posts-petg.3mf) · [底盖 STL](lid-posts/print/xuanhui-hub-lid-posts-base.stl) · [上盖 STL](lid-posts/print/xuanhui-hub-lid-posts-lid.stl) | [总装](lid-posts/solidworks/xuanhui-hub-lid-posts.sldasm) · [底盖 STEP](lid-posts/step/xuanhui-hub-lid-posts-base.step) · [上盖 STEP](lid-posts/step/xuanhui-hub-lid-posts-lid.step) |
| M2 螺钉试装件 | [3MF 工程](lid-posts/print/xuanhui-hub-fit-lid-posts-m2-a1mini-0p4mm.3mf) | [试装 3MF](lid-posts/print/xuanhui-hub-fit-lid-posts-m2.3mf) | — |
| 散热片开窗试装件 | [3MF 工程](lid-posts/print/xuanhui-hub-fit-lid-posts-heat-a1mini-0p4mm.3mf) | [试装 3MF](lid-posts/print/xuanhui-hub-fit-lid-posts-heat.3mf) | — |

<details>
<summary>备选的底盖螺柱版（base-posts）下载</summary>

| 项目 | A1 mini 打印工程 | 通用模型 | CAD 源文件 |
| --- | --- | --- | --- |
| 整套上下盖 | [3MF 工程](base-posts/print/xuanhui-hub-base-posts-a1mini-0p4mm.3mf) | [整套 3MF](base-posts/print/xuanhui-hub-base-posts-petg.3mf) · [底盖 STL](base-posts/print/xuanhui-hub-base-posts-base.stl) · [上盖 STL](base-posts/print/xuanhui-hub-base-posts-lid.stl) | [总装](base-posts/solidworks/xuanhui-hub-base-posts.sldasm) · [底盖 STEP](base-posts/step/xuanhui-hub-base-posts-base.step) · [上盖 STEP](base-posts/step/xuanhui-hub-base-posts-lid.step) |
| M2 螺钉试装件 | [3MF 工程](base-posts/print/xuanhui-hub-fit-base-posts-m2-a1mini-0p4mm.3mf) | [试装 3MF](base-posts/print/xuanhui-hub-fit-base-posts-m2.3mf) | — |
| 散热片开窗试装件 | [3MF 工程](base-posts/print/xuanhui-hub-fit-base-posts-heat-a1mini-0p4mm.3mf) | [试装 3MF](base-posts/print/xuanhui-hub-fit-base-posts-heat.3mf) | — |

</details>

## 打印建议（透明 PETG）

- 上下盖外表面贴热床，开口朝上，**关闭支撑**。上盖透明区域让 D2 传感器透光。
- 0.4 mm 喷嘴可用 0.20 mm 层高、4 道墙、顶底各 5 层、25% 填充和 0.05 mm 象脚补偿。

## 散热片开窗与装配步骤

底盖开窗 40.6 × 20.6 mm，装两片 20 × 20 × 10 mm 铝散热片，鳍片朝外。也可用一片 40 × 20 × 10 mm 散热片。

**必须加电绝缘导热垫并独立粘牢。** 散热片距主板背面的 TP1、TP2 焊盘仅约 0.55 mm，金属直接接触可能短路。外壳开窗没有夹紧力。

| `lid-posts` 底盖内侧 | `lid-posts` 上盖内侧 | `base-posts` 底盖内侧 |
| --- | --- | --- |
| ![lid-posts 底盖内侧](lid-posts/xuanhui-hub-lid-posts-base-inside.png) | ![lid-posts 上盖内侧](lid-posts/xuanhui-hub-lid-posts-inside.png) | ![base-posts 底盖内侧](base-posts/xuanhui-hub-base-posts-inside.png) |

1. 断开所有电源，用万用表确认 C34 正端对地接近 0 V，检查 PCB 背面焊脚无过高凸起。
2. 将 Hub 元件面朝上平放于底盖四个支座上，对准 USB-C 与 PH2.0 开口后合上上盖。
3. 使用 **4 颗 M2×8 螺钉**（`lid-posts` 从底面拧入，`base-posts` 从顶面拧入）对角逐步手拧至贴合，直接攻入 Ø1.8 mm 塑料盲孔（上下盖保留约 0.2 mm 接缝）。
4. 装好底部电绝缘导热垫与散热片，确认 SW2 拨轮左右拨动与中按回弹顺畅，细绝缘棒可正常触发 SW1，且 USB-C 与 PH2.0 线材可插到底。

[继续安装支架](../lamp-400/README.md#4-固定到桌边)
