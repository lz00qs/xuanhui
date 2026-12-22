# 玄晖 2611 型材 170° 桥架

[返回机械装配](../README.md)

先打印[单孔试装件](print/xuanhui-bridge-fit-170-single-hole.3mf)，确认螺丝能夹紧、定位筋能入槽，再打印[完整桥架](print/xuanhui-bridge-170.3mf)。两件都已侧放，导入后保留方向，水滴形孔的尖端朝上。

![桥架及装配局部，按 SOLIDWORKS 模型绘制](xuanhui-bridge-170.png)

| 对象 | SOLIDWORKS 2025 | STEP | 通用 3MF | STL |
| --- | --- | --- | --- | --- |
| 桥架 | [零件](solidworks/xuanhui-bridge-170.sldprt) | [STEP](step/xuanhui-bridge-170.step) | [主件](print/xuanhui-bridge-170.3mf) | [主件](print/xuanhui-bridge-170.stl) |
| 单孔试装件 | [零件](solidworks/xuanhui-bridge-fit-170-single-hole.sldprt) | [STEP](step/xuanhui-bridge-fit-170-single-hole.step) | [试装件](print/xuanhui-bridge-fit-170-single-hole.3mf) | [试装件](print/xuanhui-bridge-fit-170-single-hole.stl) |
| CM 扁平头螺丝 | [零件](solidworks/xuanhui-bridge-170-cm-m6x6-304.sldprt) | [STEP](step/xuanhui-bridge-170-cm-m6x6-304.step) | — | — |
| CM 装配检查 | [装配体](solidworks/xuanhui-bridge-170-2611-cm.sldasm) | [独立 STEP](step/xuanhui-bridge-170-2611-cm.step) | — | — |
| 圆柱包络对照 | [装配体](solidworks/xuanhui-bridge-170-2611-envelope.sldasm) | [独立 STEP](step/xuanhui-bridge-170-2611-envelope.step) | — | — |

两套装配的 STEP 和两件 STL 仍保留改名前的内部名称。重导前先按下文核对装配引用，导出 STL 时保留打印方向和毫米单位。

## 打印方向

- 主件以平整长侧壁贴床，螺丝孔轴线平行于热床。从上方看，长轴由左后指向右前。主件占地约 152.46 × 152.46 mm，高 26 mm。试装件占地 24 × 11.7 mm，高 26 mm。STL 导入单位选 mm。
- 通孔和沉孔都保留圆弧，在上方接 45° 斜面。对应圆孔直径为 6.6 mm 和 14 mm。孔座与两侧筋连成一体，定位筋也采用 45° 斜边。旋转到另一侧贴床会让尖顶朝下。
- 在 Bambu Studio 中用 A1 mini、0.4 mm 喷嘴、0.20 mm 层高、5 道墙、上下各 6 层、30% 螺旋体填充、5 mm 外侧 Brim、关闭支撑进行几何试切。两件各 130 层，未生成支撑路径。主件含 Brim 的首层约 161.8 × 161.8 mm。
- 通用 3MF 只含几何与摆位。试切使用仓库已有的 PETG 预设。使用 ABS 时请选用自己已验证的材料参数，留意长件翘曲。[拓竹 A1 mini 官方说明](https://cdn1.bambulab.com/documentation/quick-start-f507128172bdf/Quick%20start%20guide%20-%20A1%20mini-%E4%B8%AD%E6%96%87.pdf#page=14)将 ABS 列为不推荐耗材。尚未做 ABS 实物打印或热态承载试验。

## 试装与锁紧

1. 从型材端部将一颗 10 × 10 × 2 mm 方螺母滑入顶部中槽。中槽开口宽 6.4 mm，腔宽 11 mm，槽唇厚 1 mm，唇下净高约 2.20 mm。
2. 将试装件的两条定位筋放入左右窄槽。筋底宽 2 mm、高 0.7 mm。检查试装件与型材的贴合面是否有翘起或毛刺。使用 M6×6 CM 扁平头内六角螺丝，不加垫圈。用 4 mm 内六角扳手的长直端沿孔轴插入。
3. 实测螺丝抵住平底孔座时，从贴合面伸出的长度，目标为 3 mm。名义孔底厚 3 mm，扣除槽唇后螺纹重叠 2 mm，螺丝末端到槽底约 0.20 mm。若螺丝发紧而试件仍能滑动，先检查是否触底、螺母卡住或定位筋未入槽。勿靠增大扭矩压紧塑料。
4. 完整装配时每根型材先滑入两颗方螺母，再安装出线堵头。螺丝中心沿型材距裸端面 12 和 45 mm，间距 33 mm。先带上四颗螺丝，量准两裸端面顶部之间的 100 mm 间距，再交替锁紧。定位筋限制横向摆动，纵向位置靠夹紧保持。
5. 每根型材长 500 mm，两端各上扬 5°，侧视夹角 170°。堵头每侧占长 13 mm，按外形包络估算，中间约留 74.1 mm。装线后检查插头和弯线余量。仅支撑两外端时，先在低处观察整灯点亮升温后的下挠与松动，再决定是否需要额外支撑或防坠措施。

## 装配引用与复验

在 SOLIDWORKS 中分别打开两套装配体，核对本目录的桥架、[500 mm 型材](solidworks/xuanhui-bridge-170-rail-2611-500.sldprt)、[方螺母](solidworks/xuanhui-bridge-170-square-10x2.sldprt)和上级目录的 [2611 出线堵头](../parts/xuanhui-bar-2611-end-cap-cable.sldprt)。CM 版使用表中的扁平头螺丝，对照版使用[圆柱包络螺丝](solidworks/xuanhui-bridge-170-m6x6-envelope.sldprt)。修复缺失引用后按 `Ctrl+Q` 重建，重新打开并检查干涉。型材按原型材截面另建，装配未包含灯板、导线和外端支座。

## 改名前的模型核对记录

主件两端各搭接 55 mm，中部桥体厚 22 mm，宽 26 mm。主件和试装件均为 SOLIDWORKS 原生单实体。验证装配体中 13 个零件按计算位置固定，重开后实体干涉检查为 0 处，贴合面不计入干涉。

CM 版按商品图标注建模。螺丝材质为 AISI 304，螺纹 M6×1，头下长 6 mm，头径 12 mm，头厚 1.4 mm，内六角对边 4 mm。头径与孔座之间名义单边间隙为 1 mm。图中未标注内六角孔深，模型取 1 mm 作示意。头部外缘未倒圆，螺纹用光杆与光孔代替。

分别沿四个孔轴插入对边 4 mm、直段长 25 mm 的内六角工具模型，检查结果为 0 处干涉。靠近桥架中间的两颗螺丝头顶面沿孔轴距孔口约 15.4 mm，外侧两颗约 6.7 mm。工具仅用于检查，未包含在交付装配体中。圆柱包络装配保留供对比，使用直径 12 mm、高 4 mm 的简化螺丝头。
