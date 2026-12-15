# Aureveil Light 机械装配

用 SOLIDWORKS 打开 [总装](aureveil-light.SLDASM)。铝型材和堵头在 `parts/`，插头板单独保存在 [plug 子装配体](assemblies/plug.SLDASM)。

## Hub 外壳

[打开 SOLIDWORKS 装配体](assemblies/hub.SLDASM) · [先打 M2 试装件](production/hub-m2-test.3mf) · [上下壳通用 3MF](production/hub-petg.3mf) · [A1 mini 打印工程](production/hub-A1mini-0.4.3mf)

壳体外形 89.1 × 27.6 × 14.2 mm，不含伸出的三向开关。USB-C 在左端，PH2.0 四针灯线接口在右端。顶面的圆孔用于操作 SW1（BOOT），11 条圆头槽位于电源区。D2 环境光传感器上方保留完整的 1.8 mm 透明 PETG 顶板。

| 零件 | 可编辑模型 | 交换文件 | 打印网格 |
| --- | --- | --- | --- |
| 底壳 | [SLDPRT](parts/hub-base.SLDPRT) | [STEP](production/hub-base.step) | [STL](production/hub-base.stl) |
| 上盖 | [SLDPRT](parts/hub-lid.SLDPRT) | [STEP](production/hub-lid.step) | [STL](production/hub-lid.stl) |

[查看 SOLIDWORKS 透明装配预览](drawings/hub.png)

### 透明 PETG 打印

- 通用 3MF 含两个独立零件，单位 mm。上下壳均已按外表面贴热床、开口向上摆放。另一份打印工程使用 Bambu Lab A1 mini、0.4 mm 喷嘴、光面高温板和 Bambu PETG Translucent 示例配置，不含 G-code。打印前核对实际机型、板材和耗材。
- 首层与其余层均为 0.20 mm。选 Arachne 墙生成器，内外墙线宽均为 0.47 mm，4 道墙，顶底各 5 层，25% 填充，关闭支撑。侧壁厚 1.76 mm，通风槽宽 1.8 mm，槽间筋宽 1.4 mm。
- 先打试装件。它取自灯线端，含一对短壳和一片带两个 Ø2.2 孔的 1.6 mm 模拟板。模拟板的两个孔靠近灯线出口侧。试装时检查螺丝头是否低于底面、两根螺柱有无开裂、合缝是否均匀。孔偏紧时先在试件上修孔或攻 M2 螺纹，保持整件比例不变。

用 Bambu Studio 2.9.2 的上述示例配置试切，整套约 47 分钟、14.6 g，试装件约 11 分钟、2.3 g。估算值随打印机、速度和材料设置变化。

### 组装与检查

1. 准备 4 颗 M2×8 圆柱头内六角螺钉，头径不大于 4 mm，头高不大于 2 mm。底壳通孔 Ø2.4，沉孔 Ø4.6 深 2.4，沉孔顶有两层桥接台阶。上盖为 Ø1.8 深 6 的盲底孔，按直接拧入 PETG 设计，未留热熔螺母孔。
2. 断电后将 PCB 元件面朝上放到底壳四个支座上，USB-C 对准底壳缺口。合上上盖，从底面穿过 PCB，对角逐步手拧到贴合即可。按标称板厚计算，螺钉旋入深度约 4.6 mm，壳体接缝约 0.2 mm。
3. 确认 SW2 能左右拨动、中按并回弹，SW1 可用细绝缘棒按下。试插实际线材，两端的外壳包胶尺寸可能不同。装壳前后在相同照明下对比 D2 读数。首次带载需实测内部温升，保持通风槽无遮挡。

### 装配依据

板框 84.5 × 23 mm，四角 Ø2.2 通孔，中心距 80.5 × 19 mm，孔中心距相邻板边均为 2 mm。板厚按 [KiCad PCB](../hardware/aureveil-light-hub/aureveil-light-hub.kicad_pcb) 的 1.6 mm 标称值设计。[PCB STEP](../hardware/aureveil-light-hub/aureveil-light-hub.step) 的板体厚 1.51 mm，在装配中上下各留 0.045 mm。装配体内嵌了该版 PCB 的 155 个实体作为参考，示意配色，未建螺钉。更新 STEP 后需同步替换内嵌参考件再复核。

以毫米为单位，底壳原点在外底面中心，上盖绕 X 轴翻转 180° 后沿 Z 平移 14.2。原始 PCB STEP 平移 (−147.89, 103.87, 4.245) 即为装配位置。上下壳分别与板卡做了静态实体相交检查，未发现体积干涉。以 13 × 7 mm 的 USB-C 插头包胶和 12 × 6.2 mm 的灯线插头矩形截面作插拔空间检查，最小间隙分别约 0.37 和 0.35 mm。尚未实物试打，开关行程、线材配合、透光效果和温升需用实物确认。

## 更新插头板

1. 沿用 KiCad 导出的原点、轴向和单位，覆盖 [aureveil-light-plug.step](../hardware/aureveil-light-plug/aureveil-light-plug.step)。工程内只保留这一份输入文件。
2. 打开 `assemblies/plug.SLDASM`，检查 STEP 链接，按更新提示重新加载。确认板和连接器齐全、方向正确后保存。保留子装配体及其三个基准面。
3. 打开总装，按 `Ctrl+Q` 强制重建，确认总装完全定义，检查连接器与堵头开口及铝型材之间的间隙。

## 插头板定位

STEP 固定在 plug 坐标系内。总装的三条距离配合引用 plug 的基准面，另一侧为铝型材。下表单位为 mm。

| plug 基准面 | 对应位置 | plug 局部坐标 | 总装距离配合 | 间距 |
| --- | --- | --- | --- | ---: |
| 基准面1 | 板背阻焊层外表面 | Z = -0.05 | 距离18 | 2.10 |
| 基准面2 | PCB 上边 | Y = -95.25 | 距离19 | 1.70 |
| 基准面3 | PCB 端边 | X = 151.05 | 距离20 | 0.10 |

这些基准面按建模时的板外形设置。若修改板框、厚度、阻焊层或导出原点，请复核对应的基准面偏移及实际间隙。若只移动了连接器，也要复核开口对齐情况。
