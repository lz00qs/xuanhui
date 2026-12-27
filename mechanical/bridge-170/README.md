# 2611 型材 170° 桥架

[返回机械结构总览](../README.md)

两段 400 mm 型材由桥架连接，夹角 170°，两侧各上扬 5°。先打印**单孔试装件**确认定位筋入槽与螺丝夹紧手感，再打印完整桥架。

![桥架及装配局部](xuanhui-bridge-170.png)

## 下载模型

| 对象 | SOLIDWORKS | STEP | 3MF（已摆位） | STL |
| --- | --- | --- | --- | --- |
| 桥架主件 | [SLDPRT](solidworks/xuanhui-bridge-170.sldprt) | [STEP](step/xuanhui-bridge-170.step) | [3MF](print/xuanhui-bridge-170.3mf) | [STL](print/xuanhui-bridge-170.stl) |
| 单孔试装件 | [SLDPRT](solidworks/xuanhui-bridge-fit-170-single-hole.sldprt) | [STEP](step/xuanhui-bridge-fit-170-single-hole.step) | [3MF](print/xuanhui-bridge-fit-170-single-hole.3mf) | [STL](print/xuanhui-bridge-fit-170-single-hole.stl) |
| M6×6 扁平头螺丝 | [SLDPRT](solidworks/xuanhui-bridge-170-cm-m6x6-304.sldprt) | [STEP](step/xuanhui-bridge-170-cm-m6x6-304.step) | — | — |
| 装配验证模型 | [CM 螺丝版](solidworks/xuanhui-bridge-170-2611-cm.sldasm) · [包络对照](solidworks/xuanhui-bridge-170-2611-envelope.sldasm) | [CM STEP](step/xuanhui-bridge-170-2611-cm.step) · [包络 STEP](step/xuanhui-bridge-170-2611-envelope.step) | — | — |

## 打印建议

- 3MF 已侧放，长侧壁贴热床，水滴孔尖端朝上。保留原方向，关闭支撑。占地约 152.5 × 152.5 mm，高 26 mm。导入 STL 时选择毫米。
- 用 PETG 和 0.4 mm 喷嘴时，可设 0.20 mm 层高、5 道墙、顶底各 6 层、30% 螺旋体填充、5 mm 外侧 Brim。

## 安装步骤

准备 **4 颗 M6×6 304 CM 超薄扁平头内六角螺丝**（头径 12 mm、头厚 1.4 mm，不加垫圈）与 **4 颗 M6 10×10×2 mm 方螺母**。

1. 将方螺母滑入顶部中槽，试装件的定位筋卡入左右窄槽，用 4 mm 内六角扳手拧紧。如果螺丝已紧但仍能滑动，检查螺丝是否触底、定位筋是否入槽。不要硬拧。
2. 正式装配时，每段型材先滑入 2 颗方螺母（右臂给 L 形角码多留 1 颗），再装中央出线堵头。
3. 桥架四孔中心距各自型材内端 12 mm 和 45 mm。先带紧四颗螺丝并量准两段型材内端顶面间距为 **100 mm**，再交替锁紧。
4. 两中央出线堵头之间净空约 74 mm，安装跨接线后确认无硬折与挤压。

[继续组装整灯](../lamp-400/README.md#2-连接两臂)
