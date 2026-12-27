# 打印件与机械模型

[返回制作步骤](../README.md#从零制作) · [采购清单](../hardware/xuanhui-bom.xlsx) · [整灯装配图与步骤](lamp-400/README.md)

## 打印哪几个文件

默认方案只需**一个桥架和一套控制盒上下盖**。优先使用已摆好方向的 3MF。建议先打印试装件，再打印整件。

| 部件 | 先试装 | 正式打印 |
| --- | --- | --- |
| [170° 桥架](bridge-170/README.md) | [单孔试装件](bridge-170/print/xuanhui-bridge-fit-170-single-hole.3mf)，确认能卡入型材并锁紧 | [桥架 3MF](bridge-170/print/xuanhui-bridge-170.3mf)，侧放，水滴孔尖端朝上 |
| [控制盒](hub-enclosure/README.md) | [螺钉试装件](hub-enclosure/lid-posts/print/xuanhui-hub-fit-lid-posts-m2.3mf)和[散热片试装件](hub-enclosure/lid-posts/print/xuanhui-hub-fit-lid-posts-heat.3mf) | [上下盖 3MF](hub-enclosure/lid-posts/print/xuanhui-hub-lid-posts-petg.3mf)，选上盖螺柱版 `lid-posts`，开口朝上 |

两者都可用 PETG、0.20 mm 层高，关闭支撑。控制盒建议用透明 PETG。打印好后，按[整灯装配步骤](lamp-400/README.md)安装。

## 修改模型

只需查看或量尺寸，可下载[整灯 STEP](lamp-400/step/xuanhui-lamp-400.step)。用 SOLIDWORKS 编辑时，请保持 `mechanical/` 和 `hardware/` 的相对路径。

- [整灯总装](lamp-400/solidworks/xuanhui-lamp-400.SLDASM)引用[型材与堵头](assembly/parts/)、[型材装配体](assembly/xuanhui.sldasm)和[转接板装配体](assembly/xuanhui-plug.sldasm)。
- [NB-35 支架](nb-35/README.md)用于核对空间。实际开孔和承重以手头支架为准。
- 改过 [Plug 电路板](../hardware/xuanhui-plug/xuanhui-plug.kicad_pcb)外形时，按原点和毫米单位重新导出 [STEP](../hardware/xuanhui-plug/xuanhui-plug-pcb-r1.0.step)。在转接板装配体中重新加载，保留三个基准面，再回到总装按 `Ctrl+Q` 重建并检查间隙。
