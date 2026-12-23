# Hub 控制板外壳

[返回机械结构总览](../README.md)

本目录提供两套独立维护的 Hub 控制板外壳方案，均适配 **84.5 × 23 × 1.6 mm** Hub PCB 与 **4 颗 M2×8 螺钉**（头径 ≤ 4 mm、头高 ≤ 2 mm）。**上下盖必须从同一目录配套选用，不可混用。**

## 方案对比

| 方案 | 螺丝拧入方向 | 外形尺寸（长×宽×高） | 标称旋入深度 | 特点与推荐 |
| --- | --- | --- | ---: | --- |
| **上盖螺柱（`lid-posts`，整灯推荐）** | 从底面穿过 PCB 拧入上盖 | 89.1 × 27.6 × 14.2 mm | 4.6 mm | 顶面完整无沉孔、螺纹咬合更牢；角座局部避让拨轮与 PH 接口 |
| **底盖螺柱（`base-posts`）** | 从顶面穿过 PCB 拧入底盖 | 89.1 × 27.6 × 13.2 mm | 2.4 mm | 壳体更薄、底面无沉孔、四角座结构一致；**切勿用 M2×10**（会顶穿盲孔） |

| 上盖螺柱方案（`lid-posts`） | 底盖螺柱方案（`base-posts`） |
| --- | --- |
| ![上盖螺柱装配预览](lid-posts/xuanhui-hub-lid-posts.png) | ![底盖螺柱装配预览](base-posts/xuanhui-hub-base-posts.png) |

## 文件清单

每套方案的 `print/` 目录均提供 **Bambu Studio A1 mini 预设工程**（`-a1mini-0p4mm.3mf`，透明 PETG，建议“打开为工程”）与**通用 3MF / STL**（导入单位 mm）。建议先打印 M2 与散热片试装件验证配合后再打印整套外壳。

### 上盖螺柱（`lid-posts`，推荐）

| 项目 | A1 mini 打印工程 | 通用模型 | CAD 源文件 |
| --- | --- | --- | --- |
| 整套上下盖 | [3MF 工程](lid-posts/print/xuanhui-hub-lid-posts-a1mini-0p4mm.3mf) | [整套 3MF](lid-posts/print/xuanhui-hub-lid-posts-petg.3mf) · [底盖 STL](lid-posts/print/xuanhui-hub-lid-posts-base.stl) · [上盖 STL](lid-posts/print/xuanhui-hub-lid-posts-lid.stl) | [总装](lid-posts/solidworks/xuanhui-hub-lid-posts.sldasm) · [底盖 STEP](lid-posts/step/xuanhui-hub-lid-posts-base.step) · [上盖 STEP](lid-posts/step/xuanhui-hub-lid-posts-lid.step) |
| M2 螺钉试装件 | [3MF 工程](lid-posts/print/xuanhui-hub-fit-lid-posts-m2-a1mini-0p4mm.3mf) | [试装 3MF](lid-posts/print/xuanhui-hub-fit-lid-posts-m2.3mf) | — |
| 散热片开窗试装件 | [3MF 工程](lid-posts/print/xuanhui-hub-fit-lid-posts-heat-a1mini-0p4mm.3mf) | [试装 3MF](lid-posts/print/xuanhui-hub-fit-lid-posts-heat.3mf) | — |

### 底盖螺柱（`base-posts`）

| 项目 | A1 mini 打印工程 | 通用模型 | CAD 源文件 |
| --- | --- | --- | --- |
| 整套上下盖 | [3MF 工程](base-posts/print/xuanhui-hub-base-posts-a1mini-0p4mm.3mf) | [整套 3MF](base-posts/print/xuanhui-hub-base-posts-petg.3mf) · [底盖 STL](base-posts/print/xuanhui-hub-base-posts-base.stl) · [上盖 STL](base-posts/print/xuanhui-hub-base-posts-lid.stl) | [总装](base-posts/solidworks/xuanhui-hub-base-posts.sldasm) · [底盖 STEP](base-posts/step/xuanhui-hub-base-posts-base.step) · [上盖 STEP](base-posts/step/xuanhui-hub-base-posts-lid.step) |
| M2 螺钉试装件 | [3MF 工程](base-posts/print/xuanhui-hub-fit-base-posts-m2-a1mini-0p4mm.3mf) | [试装 3MF](base-posts/print/xuanhui-hub-fit-base-posts-m2.3mf) | — |
| 散热片开窗试装件 | [3MF 工程](base-posts/print/xuanhui-hub-fit-base-posts-heat-a1mini-0p4mm.3mf) | [试装 3MF](base-posts/print/xuanhui-hub-fit-base-posts-heat.3mf) | — |

## 打印建议（透明 PETG）

- **结构特性**：USB-C 位于左端、PH2.0 位于右端；顶面设 SW1（BOOT）细针操作孔与 11 条通风槽，D2 环境光传感器上方为完整透明顶板。
- **摆放与参数**：上下盖均以外表面贴热床、开口朝上打印，**关闭支撑**（沉孔已内建两层 0.2 mm 桥接台阶）。
- **参考切片参数**（0.4 mm 喷嘴，Bambu PETG Translucent）：0.20 mm 层高、Arachne 墙生成器、内外墙 0.47 mm、4 道墙、顶底各 5 层、25% 填充、**0.05 mm 象脚补偿**。

## 散热片开窗与装配步骤

两款底盖均设有 **40.6 × 20.6 mm** 矩形散热通窗，覆盖 U7（TPS55340）与双路 PT4115E（U5、U6）背面区域，适配 **2 片 20 × 20 × 10 mm 铝散热片**（双 400 mm 整灯标配，也可安装单片 40 × 20 × 10 mm 散热片），鳍片朝外。

- **绝缘提醒**：散热片靠近 USB-C 一端距板背 `TP1 / TP2` 焊盘仅约 0.55 mm，**务必使用电绝缘导热垫**隔离金属底面与 PCB，并独立粘接固定（外壳窗口不提供夹紧力）。窗口与 AE1 天线禁铺铜区相隔约 7.5 mm 以上。

| `lid-posts` 底盖内侧 | `lid-posts` 上盖内侧 | `base-posts` 底盖内侧 |
| --- | --- | --- |
| ![lid-posts 底盖内侧](lid-posts/xuanhui-hub-lid-posts-base-inside.png) | ![lid-posts 上盖内侧](lid-posts/xuanhui-hub-lid-posts-inside.png) | ![base-posts 底盖内侧](base-posts/xuanhui-hub-base-posts-inside.png) |

**装配步骤**：

1. 断电并确认 C34 放电至接近 0 V，检查 PCB 背面焊脚无过高凸起。
2. 将 Hub 元件面朝上平放于底盖四个支座上，对准 USB-C 与 PH2.0 开口后合上上盖。
3. 使用 **4 颗 M2×8 螺钉**（`lid-posts` 从底面拧入，`base-posts` 从顶面拧入）对角逐步手拧至贴合，直接攻入 Ø1.8 mm 塑料盲孔（上下盖保留约 0.2 mm 接缝）。
4. 装好底部电绝缘导热垫与散热片，确认 SW2 拨轮左右拨动与中按回弹顺畅，细绝缘棒可正常触发 SW1，且 USB-C 与 PH2.0 线材可插到底。
