# 玄晖 2611 型材 170° 桥架

[返回机械结构总览](../README.md)

先打印[单孔试装件](print/xuanhui-bridge-fit-170-single-hole.3mf)，确认螺丝能夹紧、定位筋能入槽，再打印[完整桥架](print/xuanhui-bridge-170.3mf)。两件均已按推荐方向侧放，导入切片软件后保持方向不变，使水滴形孔的尖端朝上。

![桥架及装配局部，按 SOLIDWORKS 模型绘制](xuanhui-bridge-170.png)

## 文件清单

| 对象 | SOLIDWORKS 2025 | STEP | 通用 3MF | STL |
| --- | --- | --- | --- | --- |
| 桥架主件 | [零件](solidworks/xuanhui-bridge-170.sldprt) | [STEP](step/xuanhui-bridge-170.step) | [主件](print/xuanhui-bridge-170.3mf) | [主件](print/xuanhui-bridge-170.stl) |
| 单孔试装件 | [零件](solidworks/xuanhui-bridge-fit-170-single-hole.sldprt) | [STEP](step/xuanhui-bridge-fit-170-single-hole.step) | [试装件](print/xuanhui-bridge-fit-170-single-hole.3mf) | [试装件](print/xuanhui-bridge-fit-170-single-hole.stl) |
| CM 扁平头螺丝 | [零件](solidworks/xuanhui-bridge-170-cm-m6x6-304.sldprt) | [STEP](step/xuanhui-bridge-170-cm-m6x6-304.step) | — | — |
| CM 装配检查 | [装配体](solidworks/xuanhui-bridge-170-2611-cm.sldasm) | [独立 STEP](step/xuanhui-bridge-170-2611-cm.step) | — | — |
| 圆柱包络对照 | [装配体](solidworks/xuanhui-bridge-170-2611-envelope.sldasm) | [独立 STEP](step/xuanhui-bridge-170-2611-envelope.step) | — | — |

## 打印方向与切片参考

- 主件以平整长侧壁贴床、螺丝孔轴线平行于热床，从上方看长轴沿热床对角线放置。主件占地约 152.46 × 152.46 mm，高 26 mm；试装件占地 24 × 11.7 mm，高 26 mm。STL 导入单位选 mm。
- 通孔（Ø6.6 mm）和沉孔（Ø14 mm）均保留圆弧并在上方接 45° 斜面，定位筋同样采用 45° 斜边，无需支撑。请勿翻转至另一侧贴床，否则尖顶朝下。
- 参考切片条件（Bambu Studio，A1 mini，0.4 mm 喷嘴）：0.20 mm 层高、5 道墙、上下各 6 层、30% 螺旋体填充、5 mm 外侧 Brim、关闭支撑。两件各 130 层，主件含 Brim 首层约 161.8 × 161.8 mm。
- 通用 3MF 仅含几何与摆位。使用 PETG 或耐温材料打印时请选用对应已验证参数；如使用 ABS 请注意长件翘曲（[A1 mini 官方指南](https://cdn1.bambulab.com/documentation/quick-start-f507128172bdf/Quick%20start%20guide%20-%20A1%20mini-%E4%B8%AD%E6%96%87.pdf#page=14)将 ABS 列为不推荐耗材）。

## 试装与锁紧

1. 从型材端部将 10 × 10 × 2 mm 方螺母滑入顶部中槽（槽口宽 6.4 mm，腔宽 11 mm，槽唇厚 1 mm，唇下净高约 2.20 mm）。
2. 将试装件的两条定位筋（底宽 2 mm、高 0.7 mm）卡入左右窄槽，检查贴合面无翘起或毛刺。使用 M6×6 CM 扁平头内六角螺丝（不加垫圈）配合 4 mm 内六角扳手长直端旋入。
3. 螺丝抵住平底孔座时，从贴合面伸出长度目标为 3 mm（名义孔底厚 3 mm，扣除槽唇后螺纹重叠 2 mm，末端距槽底约 0.20 mm）。若手感发紧但试件仍可滑动，先排查触底、螺母卡滞或定位筋未入槽，切勿强力拧紧压裂塑料。
4. 完整装配时每根型材先滑入两颗方螺母再装出线堵头。螺丝中心沿型材距裸端面 12 mm 和 45 mm（间距 33 mm）。先带紧四颗螺丝并量准两裸端面顶部 100 mm 间距，再交替锁紧。
5. 每根型材长 500 mm，两端各上扬 5°（侧视夹角 170°）。两侧堵头各占 13 mm，中部净空约 74.1 mm，装线后请检查插头与弯线余量。仅支撑两外端时，先在低处观察点亮升温后的挠度与松动情况，再评估是否需要额外支撑或防坠措施。

## 装配引用与几何校核

- 在 SOLIDWORKS 中打开两套装配体时，需核对本目录的桥架、[500 mm 型材](solidworks/xuanhui-bridge-170-rail-2611-500.sldprt)、[方螺母](solidworks/xuanhui-bridge-170-square-10x2.sldprt)以及 [2611 出线堵头](../assembly/parts/xuanhui-bar-2611-end-cap-cable.sldprt)的引用路径；CM 版配合扁平头螺丝，对照版配合[圆柱包络螺丝](solidworks/xuanhui-bridge-170-m6x6-envelope.sldprt)。
- 主件两端各搭接 55 mm，中部桥体厚 22 mm、宽 26 mm，均为 SOLIDWORKS 原生单实体。13 件验证装配体静态实体干涉为 0 处。
- CM 扁平头螺丝按 AISI 304 M6×1 建模：头下长 6 mm、头径 12 mm、头厚 1.4 mm、内六角对边 4 mm，头径与孔座名义单边间隙 1 mm。沿四孔轴线使用对边 4 mm、直段 25 mm 扳手包络校核为 0 干涉（内侧两颗螺钉头顶距孔口约 15.4 mm，外侧两颗约 6.7 mm）。
