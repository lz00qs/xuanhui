# 玄晖控制板外壳

[返回机械结构总览](../README.md)

上盖螺柱（`lid-posts`）和底盖螺柱（`base-posts`）是两套独立维护的外壳方案，均使用 **4 颗 M2×8 圆柱头内六角螺钉**，螺钉从带大沉孔的一面穿过 PCB 拧入另一面的螺柱。两套方案的安装方向、PCB 高度与接口开口不同，**上下盖请从同一目录配套使用**。

## 方案对比

| 方案 | 螺丝安装方向 | 壳高 | 标称旋入深度 | SOLIDWORKS | A1 mini · 0.4 mm 打印工程 |
| --- | --- | ---: | ---: | --- | --- |
| [上盖螺柱](lid-posts/README.md) | 从底面拧入上盖 | 14.2 mm | 4.6 mm | [装配体](lid-posts/solidworks/xuanhui-hub-lid-posts.sldasm) | [M2 试装](lid-posts/print/xuanhui-hub-fit-lid-posts-m2-a1mini-0p4mm.3mf) · [整套](lid-posts/print/xuanhui-hub-lid-posts-a1mini-0p4mm.3mf) |
| [底盖螺柱](base-posts/README.md) | 从顶面拧入底盖 | 13.2 mm | 2.4 mm | [装配体](base-posts/solidworks/xuanhui-hub-base-posts.sldasm) | [M2 试装](base-posts/print/xuanhui-hub-fit-base-posts-m2-a1mini-0p4mm.3mf) · [整套](base-posts/print/xuanhui-hub-base-posts-a1mini-0p4mm.3mf) |

两套方案均采用齐边角座：上盖螺柱方案顶面无螺钉沉孔且螺纹咬合更长，角座局部为 SW2 与 PH 接口让位；底盖螺柱方案四个角座截面一致、壳体更薄、底面无沉孔。建议先打印对应试装件验证锁紧手感与散热片配合。

## 目录结构

`lid-posts/` 与 `base-posts/` 内部文件组织完全一致（文件名末尾 `-lid` 为上盖，`-base` 为底盖）：

| 子目录 | 用途 |
| --- | --- |
| `solidworks/` | `.sldasm` 装配体与 `.sldprt` 可编辑零件（移动时需成组保留） |
| `step/` | 供其他 CAD 软件查看或二次修改的 STEP 实体 |
| `print/` | 3D 打印文件：`xuanhui-hub-fit-*` 为试装件（`-m2` 螺钉试装、`-heat` 散热片试配）；`-a1mini-0p4mm.3mf` 带 Bambu Studio 打印预设，其余 `.3mf` / `.stl` 为通用几何（导入单位 mm） |

## 底部散热片开口

两款底盖均适配 **40 × 20 × 10 mm** 散热片，矩形通窗为 **40.6 × 20.6 mm**（居中每边留 0.3 mm），平底朝向 PCB 背面、鳍片朝外，覆盖升压芯片 U7（TPS55340）与双路 PT4115E（U5、U6）背面区域。

以底盖外底面中心为原点（X 正向朝 PH 接口，Y 正向朝 SW2），窗口中心为 (15.8, 1.0) mm，边界 X = −4.5 至 36.1 mm、Y = −9.3 至 11.3 mm，与 PH 端角座间距 0.65 mm，长边外侧底板宽 2.5 mm（SW2 侧）与 4.5 mm。

| 方案 | 外底面至 PCB 背面 | 散热片突出量（不含导热层） | A1 mini 开窗试装件 |
| --- | ---: | ---: | --- |
| 上盖螺柱 | 4.2 mm | 5.8 mm | [7 分 58 秒，2.26 g](lid-posts/print/xuanhui-hub-fit-lid-posts-heat-a1mini-0p4mm.3mf) |
| 底盖螺柱 | 3.6 mm | 6.4 mm | [8 分钟，2.30 g](base-posts/print/xuanhui-hub-fit-base-posts-heat-a1mini-0p4mm.3mf) |

- 建议先打印 52 mm 长底盖试装截段验证间隙。过紧时仅调整底盖中“散热片开口”草图长宽，保持中心和孔距不变。
- **绝缘与天线检查**：散热片居中时 USB-C 端边缘距板背 TP1/TP2 焊盘边缘仅约 0.55 mm，务必使用电绝缘导热垫隔开金属底面与 PCB，并独立固定散热片（窗口不提供夹紧力）。窗口与 AE1 天线四层禁铺铜区投影相隔约 7.77 mm（极偏约 7.47 mm），装配后建议实测 Wi-Fi 信号与带载温升。

## 透明 PETG 打印参考

- 外形长宽 89.1 × 27.6 mm（不含 SW2 拨杆）；USB-C 在左端，PH2.0 四针接口在右端；顶面设 SW1（BOOT）操作孔与 11 条圆头通风槽（槽宽 1.8 mm、筋宽 1.4 mm）；D2 环境光传感器上方为完整 1.8 mm 透明顶板。
- 上下盖均以外表面贴热床、开口朝上打印。贴床边 0.6 mm × 45° 倒角，接缝两侧各 0.4 mm × 45° 倒角，两壳装配间隙 0.2 mm。
- A1 mini 工程参考参数：0.4 mm 喷嘴、光面高温板、Bambu PETG Translucent、**0.05 mm 象脚补偿**、0.20 mm 层高、Arachne 墙生成器、内外墙线宽 0.47 mm、4 道墙、顶底各 5 层、25% 填充、关闭支撑（不含 G-code，打印前请核对机型、热床与耗材）。
- M2 试装件取自 USB-C 端并附带 1.6 mm 模拟板（将 Ø2.2 孔朝向 USB-C 开口试装），用于确认无晃动、合缝均匀且螺柱无发白开裂。

## PCB 尺寸与装配注意事项

- PCB 板框 84.5 × 23 mm，四个 Ø2.2 通孔中心距 80.5 × 19 mm（距相邻板边 2 mm），按 [Hub KiCad PCB](../../hardware/xuanhui-hub/xuanhui-hub.kicad_pcb) 标称 1.6 mm 板厚设计；参考模型见 [Hub PCB STEP](../../hardware/xuanhui-hub/xuanhui-hub-pcb-r1.0.step)（板体厚 1.51 mm，装配中上下各留 0.045 mm）。
- 断电装配并确认 PCB 平放，对角逐步手拧至贴合（保留约 0.2 mm 接缝）。装好后检查 SW2 左右拨动、中按与回弹，确认可用细绝缘棒触发 SW1，试插实际线材并保持通风槽无遮挡。
