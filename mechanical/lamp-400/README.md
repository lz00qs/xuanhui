# 双 400 mm 整灯总装

[返回机械结构总览](../README.md) · [SOLIDWORKS 2025 总装](solidworks/xuanhui-lamp-400.SLDASM) · [独立 STEP](step/xuanhui-lamp-400.step) · [L 形角码零件](solidworks/xuanhui-bracket-l65.SLDPRT)

![整灯实物角度视图](xuanhui-lamp-400.png)

## 整机结构与装配尺寸

| 部位 | 规格与安装位置 |
| --- | --- |
| **灯头** | 两段 400 mm [2611 铝型材](solidworks/xuanhui-rail-2611-400.sldprt)（不含堵头），经 [170° 桥架](../bridge-170/README.md)连接，内端间距 100 mm、每侧向外上扬 5°（两外端顶面水平跨度约 897 mm）。 |
| **灯板与插头** | 每侧 4 块 [Bar 2.0](solidworks/xuanhui-bar-2.SLDPRT)（99.5 × 24 mm），板间及端部余量约 0.4 mm。两中央端与右外端装出线堵头及 [Plug](../assembly/xuanhui-plug.sldasm)（共 3 块），左外端装实心堵头。 |
| **L 形角码** | 65 × 32 × 19 mm、厚 3 mm 镀锌双槽角码，在右臂顶槽内用 1 颗 M6×6 螺丝与方螺母固定（中心距右臂内端 80 mm），长边向左前方伸出与型材成 50°。 |
| **NB-35 支架** | 双节 350 mm 悬臂（见 [nb-35/README.md](../nb-35/README.md)），末端 1/4″-20 UNC 螺柱横向穿过角码立边并用 1/4″-20 薄螺母锁紧。 |
| **控制盒** | 采用[上盖螺柱外壳](../hub-enclosure/README.md)（`lid-posts`），内置 Hub 主控板，底部开窗处经绝缘导热垫安装 **2 片 20 × 20 × 10 mm 铝散热片**，固定在支架下臂侧。 |
| **线束** | 右外端至控制盒使用 1 根 **50 cm** PH2.0 4P 双头反向线（外穿 8 mm 橙色编织套管），双臂中央使用 1 根 **10 cm** PH2.0 4P 双头同向跨接线。 |

![桥架、跨接线、角码和支架末端](xuanhui-bracket-l65.png)

## 在 SOLIDWORKS 中调节支架姿态

| 初始姿态（上臂下倾 16°） | 调高姿态（上臂上仰 4°） |
| --- | --- |
| ![初始姿态前视图](xuanhui-lamp-400-front.png) | ![调高后前视图](xuanhui-lamp-400-raised.png) |

1. 打开 [xuanhui-lamp-400.SLDASM](solidworks/xuanhui-lamp-400.SLDASM)，按 `Ctrl+1` 切到前视图，使用「移动零部件 → 自由拖动」按住黑色主杆宽面即可调节伸出距离与灯头高度（右侧线缆模型会随接口自动跟随）。
2. 松手后按 `Ctrl+B` 重建以更新拉簧长度（如首次只更新销距，再按一次即可）。
3. 如需精确定位角度，在特征树「配合」中解除压缩「下臂定位角」「上臂定位角」并修改数值（初始为 95° / 106°）；重新压缩即可恢复自由拖动。
4. 按空格键可切换预设视角（实物角度 / 支架总览 / 桥架和角码局部）；如需迁移或分享工程，请使用 SOLIDWORKS「打包」或保持整个仓库目录结构不变。

> 仓库另附单独的支架装配体 [xuanhui-arm-400.sldasm](solidworks/xuanhui-arm-400.sldasm)（与整灯共用拉簧零件，请勿同时修改保存）。STEP 文件为静态导出，仅保留初始姿态；模型中的线缆弯曲与拉簧仅作空间参考，不模拟实际弹力、承重与机械止挡。
