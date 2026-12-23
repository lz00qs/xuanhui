# 2611 型材 170° 桥架

[返回机械结构总览](../README.md)

用于将两段 2611 铝型材（整灯标配双 400 mm，同样兼容更长型材）以 170° 夹角连接，每侧向外上扬 5°，内端顶面间距 100 mm。建议先打印**单孔试装件**确认定位筋入槽与螺丝夹紧手感，再打印完整桥架。

![桥架及装配局部](xuanhui-bridge-170.png)

## 文件清单

| 对象 | SOLIDWORKS | STEP | 3MF（已摆位） | STL |
| --- | --- | --- | --- | --- |
| 桥架主件 | [SLDPRT](solidworks/xuanhui-bridge-170.sldprt) | [STEP](step/xuanhui-bridge-170.step) | [3MF](print/xuanhui-bridge-170.3mf) | [STL](print/xuanhui-bridge-170.stl) |
| 单孔试装件 | [SLDPRT](solidworks/xuanhui-bridge-fit-170-single-hole.sldprt) | [STEP](step/xuanhui-bridge-fit-170-single-hole.step) | [3MF](print/xuanhui-bridge-fit-170-single-hole.3mf) | [STL](print/xuanhui-bridge-fit-170-single-hole.stl) |
| M6×6 扁平头螺丝 | [SLDPRT](solidworks/xuanhui-bridge-170-cm-m6x6-304.sldprt) | [STEP](step/xuanhui-bridge-170-cm-m6x6-304.step) | — | — |
| 装配验证模型 | [CM 螺丝版](solidworks/xuanhui-bridge-170-2611-cm.sldasm) · [包络对照](solidworks/xuanhui-bridge-170-2611-envelope.sldasm) | [CM STEP](step/xuanhui-bridge-170-2611-cm.step) · [包络 STEP](step/xuanhui-bridge-170-2611-envelope.step) | — | — |

## 打印建议

- **摆放方向**：3MF 文件已按推荐侧放姿态摆好（平整长侧壁贴热床、沿热床对角线摆放，占地约 152.5 × 152.5 mm，高 26 mm）。水滴形通孔与定位筋均为 45° 斜面，**切勿翻转至另一侧贴床**，否则尖顶朝下。STL 导入单位选 mm。
- **推荐切片参数**（0.4 mm 喷嘴，PETG 等耐温耗材）：0.20 mm 层高、5 道墙、顶底各 6 层、30% 螺旋体填充、5 mm 外侧 Brim、**关闭支撑**（A1 mini 等开放式机型不建议用 ABS，易翘曲）。

## 安装步骤

所需紧固件：**4 颗 M6×6 304 CM 超薄扁平头内六角螺丝**（头径 12 mm、头厚 1.4 mm，不加垫圈）与 **4 颗 M6 10×10×2 mm 方螺母**。

1. 先用单孔试装件试装：将方螺母滑入 2611 型材顶部中槽，桥架两条定位筋卡入左右窄槽，用 4 mm 内六角扳手拧入 M6×6 螺丝确认可稳固夹紧（若手感发紧但仍可滑动，先排查触底或定位筋未入槽，切勿硬拧压裂塑料）。
2. 正式装配时，每段型材先滑入 2 颗方螺母（右臂如安装 L 形角码需再多预装 1 颗），再装中央出线堵头。
3. 桥架四孔中心距各自型材内端 12 mm 和 45 mm。先带紧四颗螺丝并量准两段型材内端顶面间距为 **100 mm**，再交替锁紧。
4. 两中央出线堵头之间净空约 74 mm，安装跨接线后确认无硬折与挤压。
