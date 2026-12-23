# 玄晖硬件与生产文件

本目录按 **8 串样板** 整理。1 台灯使用 1 块 Hub 和 8 块 Bar 2.0。Plug 用量取决于分段和线束。先看[待确认与实测清单](../docs/verification.md)、[整机备料表](../docs/assembly-parts.csv)和[装配接线图](../docs/assembly.md)。

> **Hub、Plug 和拼板仅供工艺复核，暂勿投板。** 按嘉立创规则检查，三者分别有 9、2、4 项间距错误。Bar 无 DRC 错误，仍有丝印字高警告。所有模块在贴片前仍需核准采购料号、极性和旋转。

## 生产文件索引

每行文件配套使用。Gerber ZIP 含铜层、双面阻焊、丝印、锡膏、板框、PTH / NPTH 钻孔及钻孔图。BOM 数量按单板或单拼计算。位号表列出每个基础位号的贴装次数，IPC-D-356 网表供电测复核，iBOM 下载后可离线打开。

| 模块与修订 | 制板 | 贴片 | 复核 | 贴装数 |
| --- | --- | --- | --- | ---: |
| Hub 主控板 1.0 | [Gerber](xuanhui-hub/production/xuanhui-hub-gerber-r1.0.zip) | [BOM](xuanhui-hub/production/xuanhui-hub-bom-r1.0.csv) · [CPL](xuanhui-hub/production/xuanhui-hub-cpl-r1.0.csv) | [位号](xuanhui-hub/production/xuanhui-hub-designators-r1.0.csv) · [IPC](xuanhui-hub/production/xuanhui-hub-netlist-r1.0.ipc) · [iBOM](xuanhui-hub/bom/xuanhui-hub-ibom-r1.0.html) | 77 |
| Bar 灯条 2.0 | [Gerber](xuanhui-bar/production/xuanhui-bar-gerber-r2.0.zip) | [BOM](xuanhui-bar/production/xuanhui-bar-bom-r2.0.csv) · [CPL](xuanhui-bar/production/xuanhui-bar-cpl-r2.0.csv) | [位号](xuanhui-bar/production/xuanhui-bar-designators-r2.0.csv) · [IPC](xuanhui-bar/production/xuanhui-bar-netlist-r2.0.ipc) · [iBOM](xuanhui-bar/bom/xuanhui-bar-ibom-r2.0.html) | 30 |
| Plug 转接板 1.0 | [Gerber](xuanhui-plug/production/xuanhui-plug-gerber-r1.0.zip) | [BOM](xuanhui-plug/production/xuanhui-plug-bom-r1.0.csv) · [CPL](xuanhui-plug/production/xuanhui-plug-cpl-r1.0.csv) | [位号](xuanhui-plug/production/xuanhui-plug-designators-r1.0.csv) · [IPC](xuanhui-plug/production/xuanhui-plug-netlist-r1.0.ipc) · [iBOM](xuanhui-plug/bom/xuanhui-plug-ibom-r1.0.html) | 1 |
| Panelization 拼板 1.0 | [Gerber](xuanhui-panelization/production/xuanhui-panelization-gerber-r1.0.zip) | [BOM](xuanhui-panelization/production/xuanhui-panelization-bom-r1.0.csv) · [CPL](xuanhui-panelization/production/xuanhui-panelization-cpl-r1.0.csv) | [位号](xuanhui-panelization/production/xuanhui-panelization-designators-r1.0.csv) · [IPC](xuanhui-panelization/production/xuanhui-panelization-netlist-r1.0.ipc) · [iBOM](xuanhui-panelization/bom/xuanhui-panelization-ibom-r1.0.html) | 92 |

坐标为 KiCad 绝对坐标，单位 mm，Y 向上，角度归一到 [0°, 360°)，本版所有贴装件均在顶面。板载天线 AE1、TP 焊盘和不装件不计入贴片 BOM / CPL。

## 元器件采购

[采购 BOM（Excel）](xuanhui-bom.xlsx) 的首页汇总单板价格，Hub、Bar、Plug 各有一张明细表。编辑各表的「单价（元）」即可按单板用量重算。缺价时只显示已知小计，补齐后显示单板总价。R1、R3 不装，拼板不重复计费。

Excel 的「链接」指向采购商品页。立创商城首档价和 SW2 淘宝标价采集于 2026-12-23，其余淘宝价按 2026-12-04 成交价折算。备注中的 `10+` 表示 10 颗起。2700 K 和 5000 K 灯珠均按每颗 0.10 元估算，每块 Bar 各装 15 颗。单板金额只计实装元件，不含起订余料、PCB、贴片、运费及[整机线束和结构件](../docs/assembly-parts.csv)。下单前请复核价格、库存和具体规格。

`production/` 内的贴片 BOM 和 CPL 是嘉立创上传文件，不含价格。离线 iBOM 只显示元件值和封装等装配信息。

- **Hub** 的 41 种贴装物料均已核价，其中 38 种有立创编号。D1/D3/D4、Q1、SW2 自购，贴片 BOM 对应三行的立创编号留空。灯珠由用户自购，见[淘宝搜索词与焊盘尺寸](../docs/assembly.md#选购灯珠)。
- **SW2** 选用[淘宝 TM-2024A 二档拨轮开关](https://item.taobao.com/item.htm?id=1076714980321)，按页面标价 1.00 元/个核算，未扣平台红包。
- **J1** 选用[金航标 KH-TYPE-C-16P（C709357）](https://item.szlcsc.com/747093.html)，5 个起购，单价 0.4503 元。XKB 是 KiCad 封装名称。定位孔、信号焊盘和外壳脚槽与[金航标图纸](https://atta.szlcsc.com/upload/public/pdf/source/20261012/8EEE7842CBD56F0BF0E3E4707E4F919D.pdf)一致，板边位置有差异，见[试装清单](../docs/verification.md#2-采购焊接和装配前请确认)。
- **Y1** 保留[扬兴 XL7EL89CMI-111YLC-40M（C49304716）](https://item.szlcsc.com/51766392.html)，5 颗起购，按每颗 0.47006 元核算，查价时需订货。[星通时频 SX1B40.000F1010F30（C7301963）](https://item.szlcsc.com/8272216.html) 仅作备选，5 颗起购每颗 0.5616 元。两款均为 40 MHz、10 pF、2016 四脚，频率稳定度分别为 ±20 ppm 和 ±30 ppm。换料前复核起振和频偏。
- **按淘宝成交价核算** 共 12 行。Q1 用 AO3400，20 只装 1.50 元，折合每只 0.075 元。D1、D3、D4 工程值保留 SS56，按 SS56A（SMA）每只 0.14 元核价。这两行的贴片 BOM 立创编号均留空。U2 链接指向[立创商城 C128396](https://item.szlcsc.com/139681.html)，按淘宝历史成交价每只 0.91 元核算。立创价格偏贵，建议也在淘宝搜索 `TS3USB221ARSER` 比价。
- **贴片选型** 见[采购料号与来源](parts.csv)。表内 12 种电阻、11 种电容、4 种电感共 60 个贴装位号。淘宝商品与立创推荐料可能存在厂牌和额定参数差异。采购前请核对 C34 的纹波电流、L2 至 L5 的饱和电流和温升、Q1 的厂牌及引脚。U7 订单标为「散新货」，需复核来源及批次。
- **换料时**同步更新原理图、PCB、[选型表](parts.csv)和 Excel 明细。Hub 阻容和电感的 `PN`、`Manufacturer` 和 `LCSC` 保存在 KiCad 隐藏字段。导出脚本按表名 Hub、Bar、Plug 核对模块、位号、用量、元件值、封装及立创编号，保留手工填写的单价和备注。仅改价格无需重导生产文件。

## 板卡与装配约定

| 可编辑工程 | 板框外接尺寸 | 铜层 | 用途 |
| --- | --- | ---: | --- |
| [Hub](xuanhui-hub/xuanhui-hub.kicad_pro) · [原理图](xuanhui-hub/xuanhui-hub.kicad_sch) · [PCB](xuanhui-hub/xuanhui-hub.kicad_pcb) | 84.5 × 23 mm | 4 | ESP32-C3、CH224Q、TPS55340 和两路 PT4115E |
| [Bar](xuanhui-bar/xuanhui-bar.kicad_pro) · [原理图](xuanhui-bar/xuanhui-bar.kicad_sch) · [PCB](xuanhui-bar/xuanhui-bar.kicad_pcb) | 99.5 × 24 mm | 2 | 单板冷暖各 15 颗并联，适配 2611 型材 |
| [Plug](xuanhui-plug/xuanhui-plug.kicad_pro) · [原理图](xuanhui-plug/xuanhui-plug.kicad_sch) · [PCB](xuanhui-plug/xuanhui-plug.kicad_pcb) | 12 × 21 mm | 2 | 4 芯转接板，两个 Ø2.2 孔由 Edge.Cuts 圆定义，因此钻孔表为空 |
| [Panelization](xuanhui-panelization/xuanhui-panelization.kicad_pro) · [PCB](xuanhui-panelization/xuanhui-panelization.kicad_pcb) | 99.5 × 99 mm | 2 | 每拼 3 块 Bar 和 2 块 Plug，独立维护的拼板布局 |

四套工程均按 FR4、1.6 mm 板厚和 0.035 mm 铜建模。Bar 与拼板指定白色阻焊。Plug 独立工程沿用 Bar 的双层芯板结构，未指定阻焊颜色。选择拼板时，3 拼提供 9 块 Bar 和 6 块 Plug，另备 1 块 Hub。选择独立板时按实际数量备料。单板和拼板的坐标、板框和钻孔必须配套使用。

### Hub 1.0

| 位号 | 样板实装 | 检查重点 |
| --- | --- | --- |
| R1、R3 | DNP，不装 | 保留焊盘和阻焊开窗，专用封装不出锡膏 |
| R2、Q1 | 0 Ω、AO3400，均装 | 保留 GPIO6 开漏控制与 CH224_PG 关断路径 |
| R4 | 4.7 kΩ，装 | 下拉 USB_SEL，USB 默认连接 ESP32-C3 |
| R19、R20 | 261 kΩ、10 kΩ | 标称约 33.31 V，网络名保留 `+36V`，以 C34 实测为准 |
| C2、C6、C8、C14、C15、C16、C18、C24、C30、C32、C33、C35、C37 | 100 nF 50 V，0402 X7R | 13 颗共用 [C960916](https://item.szlcsc.com/1040307.html)，重点复核输入和母线上的有效容量 |
| C9、C12 | 15 pF 50 V，C0G ±2% | [C501823](https://item.szlcsc.com/514582.html)，晶振负载 |
| C22、C27、C29、C31 | 10 nF、56 nF、1 nF、22 nF，均为 50 V | C29 选 C0G ±5%，其余选 X7R ±10% |
| C5、C17、C19 | 22 µF 10 V，0603 | 保留原耐压，接 3.3 V |
| R13、R18 | 0.2 Ω，1206 | 推荐 [C42460613](https://item.szlcsc.com/44545414.html)，±1%、1 W，复核温升与降额 |

L2、L4 的现有焊盘与所选型号的推荐焊盘有差异，详见[选型表](parts.csv)。L4 的[商城参数表](https://item.szlcsc.com/48095461.html)与所附增益承认书的电流数值不同，选型表采用承认书的典型值。请在投产前核对料盘批次、电感饱和电流和温升电流。C34 为有极性铝电解，另需核对高频纹波能力和外壳净高。

### Bar 2.0、Plug 与拼板

- D1–D30 中奇数为 2700 K，偶数为 5000 K。两排灯珠的朝向相反。单板右端 TP2 接 W+，旧板此处可能错印为 W−。请按[接线图](../docs/assembly.md)辨认。
- 已确认 Plug 的 J2.5 和 J2.6 仅用于机械固定。单板与拼板均保留两个独立的贴片焊盘和锡膏，标为 NC，不接地。Hub 上同名板座的固定脚仍接 GND。板外线束只用 J2.1–4，两个板座的针序相反。
- 拼板从下至上三块 Bar 的位号分别无后缀、带 `_2`、带 `_3`。左、右 Plug 的板座为 J2、J2_2，焊线端分别带 `_4`、`_5`。不同子板的同名信号已拆成独立网络，电测时不要把跨板焊盘视作同一网络。工艺辅助线位于 Dwgs.User，分板前复核连接桥与铣槽。
- [Hub STEP](xuanhui-hub/xuanhui-hub-pcb-r1.0.step) 和 [Plug STEP](xuanhui-plug/xuanhui-plug-pcb-r1.0.step) 留作[机械定位](../mechanical/README.md)参考，未随实装变更重导。装配以本次 BOM 和 iBOM 为准。

## 嘉立创加工规则

板厂为嘉立创。以下参数按 [PCB 加工能力表](https://www.jlc.com/portal/vtechnology.html) 中的 1 oz FR4 和[下单工艺说明](https://www.jlc.com/portal/server_guide_112.html)设置，单位均为 mm。KiCad 的「电路板配置 → 设计规则 → 约束」保存在各工程的 `.kicad_pro`。针对特定对象及内层的附加规则见 [Hub](xuanhui-hub/xuanhui-hub.kicad_dru)、[Bar](xuanhui-bar/xuanhui-bar.kicad_dru)、[Plug](xuanhui-plug/xuanhui-plug.kicad_dru)、[拼板](xuanhui-panelization/xuanhui-panelization.kicad_dru) 的自定义规则文件。

| 检查项 | Hub 四层 | Bar、Plug、拼板双层 |
| --- | ---: | ---: |
| 最小线宽 / 线距 | 0.09 / 0.09 | 0.10 / 0.10 |
| 过孔最小钻径 / 外径 / 单边焊环 | 0.15 / 0.25 / 0.05 | 0.15 / 0.25 / 0.05 |
| 机械钻孔孔边间距 / 插件孔之间 | 0.20 / 0.45 | 0.20 / 0.45 |
| 插件孔最小单边焊环 | 0.15 | 0.18 |
| 金属化槽最小宽度 / 非金属化槽最小宽度 | 0.35 / 1.00 | 0.50 / 1.00 |
| 非金属化孔至铜 / CNC 板边或槽壁至铜 | 0.20 / 0.20 | 0.20 / 0.20 |
| 内层过孔孔边 / 插件孔孔边至异网铜 | 0.20 / 0.30 | 无内层 |
| 字高 / 笔画 / 字符到露铜焊盘 | 1.00 / 0.10 / 0.15 | 1.00 / 0.10 / 0.15 |

- **布线。** 上表是加工下限。现有默认网络类保留 0.14 mm（Hub）和 0.20 mm（双层）的间距，普通焊盘到走线至少 0.10 mm。通用孔到异网铜下限按过孔最小焊环加线距取 0.14 / 0.15 mm，非金属化孔和内层另受专门规则约束。0.15 mm 钻孔属于非常规能力，现有默认过孔仍用 0.30 mm 钻径。
- **板边与分板。** 现有拼板在 Edge.Cuts 上画出两条 2 mm 宽铣槽与连接桥，按 CNC 检查。按[嘉立创设计优化建议](https://www.jlc.com/portal/server_guide_39801.html)，铺铜区单独留 0.30 mm 板边间距。未定义 V 割线，若改用 V 割需单独校核中心线至铜至少 0.40 mm。椭圆焊盘槽由自定义规则检查槽宽，板框内铣槽、槽长和断桥方式需对照生产稿复核。
- **阻焊与丝印。** 全局阻焊扩展为 0，沿用封装局部设置。白油 Bar 和拼板的最小阻焊桥为 0.13 mm，Hub、独立 Plug 暂按普通彩油设 0.10 mm。若选黑油或白油也应调整至 0.13 mm 并重导。常规丝印建议笔画至少 0.15 mm，字高不足 1 mm 时请按[字符设计规范](https://www.jlc.com/portal/server_guide_10417.html)复核可读性。

## 重新导出与检查

本次使用 KiCad 10.0.8。仓库根目录执行以下命令。需要 Python 3.9+，并确保 `kicad-cli` 在 PATH 中。

```sh
# 核对并复制采购 BOM，重建工艺复核包，先写入临时目录
out="$(mktemp -d)"
python3 scripts/export-production.py --review --output "$out"

# 解决 DRC 错误后，正常更新各工程的 production/，会覆盖同名文件
python3 scripts/export-production.py
```

脚本核对层表与叠层，运行 ERC、补铜后的 DRC、单板原理图一致性检查，比较原理图 BOM、PCB 坐标、锡膏层位号及拼板用料。默认遇到 DRC 错误会在更新生产文件前停止。`--review` 仅用于工艺复核，按模块限制板边及孔间距错误的种类和数量，并逐条打印。请对照[待处理的具体位置](../docs/verification.md)核对，复核包不能直接送厂。板框、层数、料号或修订改变时同步更新脚本中的装配约束和本页索引。

交互式 BOM 另用 InteractiveHtmlBom 2.12.0。将 `KICAD_PYTHON` 指向能导入 `pcbnew` 的 Python，将 `IBOM` 指向插件内的 `generate_interactive_bom.py`，在仓库根目录执行。

```sh
for pcb in "$PWD"/hardware/xuanhui-*/*.kicad_pcb; do
    INTERACTIVE_HTML_BOM_NO_DISPLAY=1 "$KICAD_PYTHON" "$IBOM" "$pcb" --use-ini --extra-data-file "$pcb" || exit 1
done
```

项目库 [xuanhui.pretty](xuanhui.pretty/) 含无锡膏 0402 与 J2 封装，请保持其与各工程的相对路径。其他自定义器件已嵌入原理图及 PCB，更新外部库或重建完整 3D 模型仍需对应的 `*_lz00qs` 库和 `lz00qsKiCADLib` 变量。Fabrication Toolkit 配置保留供手动使用，[旧命名脚本](../scripts/normalize-kicad-exports.py)仅改名，不做上述检查或补录采购料号。

## 历史文件

工程修订号沿用既有命名。旧版 Hub 和拼板的文件名与本版有重名，使用时请核对 **R1 / R3 不装、R19 为 261 kΩ、冷白为 5000 K**。原先的 Bar 1.0 为 32 颗灯珠，与 2.0 的位置和冷暖分配不同。旧导出只保留在 Git 历史中，若需要追溯，可在有完整历史的仓库执行以下命令，勿将其用于本版贴片。

```sh
git archive --format=zip -o /tmp/xuanhui-legacy-bed8617.zip bed8617 -- 'hardware/*/production/*' 'hardware/*/bom/*'
```
