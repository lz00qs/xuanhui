# 备料、打板与焊接

[制作步骤](../README.md#从零制作) · [采购清单](xuanhui-bom.xlsx) · [下单参数](#推荐投板工艺) · [焊接与接线](#焊接与接线) · [电路与引脚](../docs/hardware-guide.md)

一盏灯用 **1 块主控板（Hub）、8 块灯板（Bar）和 3 块转接板（Plug）**。按拼板下单只需两种文件。数量按用量算，工厂起订量另计。

| 下单文件 | 一盏灯需要 | 拿到后怎么用 |
| --- | --- | --- |
| [Hub 主控板 Gerber](xuanhui-hub/production/xuanhui-hub-gerber-r1.0.zip) | 1 块 | 装入控制盒 |
| [灯板和转接板拼板 Gerber](xuanhui-panelization/production/xuanhui-panelization-gerber-r1.0.zip) | 3 拼 | 每拼 3 块灯板、2 块转接板。分板后共 9 块灯板、6 块转接板，余下备用 |

用了拼板就不用再单独下单 Bar 和 Plug。委托贴片时，附上同一行的元件表（BOM）和坐标文件（CPL）。自己焊接可下载 iBOM，用浏览器打开，按位号查位置。

<details>
<summary>生产文件索引（含单板、贴片坐标和离线 iBOM）</summary>

| 模块与修订 | 制板 | 贴片 | 复核 | 贴装数 |
| --- | --- | --- | --- | ---: |
| Hub 主控板 1.0 | [Gerber](xuanhui-hub/production/xuanhui-hub-gerber-r1.0.zip) | [BOM](xuanhui-hub/production/xuanhui-hub-bom-r1.0.csv) · [CPL](xuanhui-hub/production/xuanhui-hub-cpl-r1.0.csv) | [位号](xuanhui-hub/production/xuanhui-hub-designators-r1.0.csv) · [IPC](xuanhui-hub/production/xuanhui-hub-netlist-r1.0.ipc) · [iBOM](xuanhui-hub/bom/xuanhui-hub-ibom-r1.0.html) | 77 |
| Bar 灯条 2.0 | [Gerber](xuanhui-bar/production/xuanhui-bar-gerber-r2.0.zip) | [BOM](xuanhui-bar/production/xuanhui-bar-bom-r2.0.csv) · [CPL](xuanhui-bar/production/xuanhui-bar-cpl-r2.0.csv) | [位号](xuanhui-bar/production/xuanhui-bar-designators-r2.0.csv) · [IPC](xuanhui-bar/production/xuanhui-bar-netlist-r2.0.ipc) · [iBOM](xuanhui-bar/bom/xuanhui-bar-ibom-r2.0.html) | 30 |
| Plug 转接板 1.0 | [Gerber](xuanhui-plug/production/xuanhui-plug-gerber-r1.0.zip) | [BOM](xuanhui-plug/production/xuanhui-plug-bom-r1.0.csv) · [CPL](xuanhui-plug/production/xuanhui-plug-cpl-r1.0.csv) | [位号](xuanhui-plug/production/xuanhui-plug-designators-r1.0.csv) · [IPC](xuanhui-plug/production/xuanhui-plug-netlist-r1.0.ipc) · [iBOM](xuanhui-plug/bom/xuanhui-plug-ibom-r1.0.html) | 1 |
| Panelization 拼板 1.0 | [Gerber](xuanhui-panelization/production/xuanhui-panelization-gerber-r1.0.zip) | [BOM](xuanhui-panelization/production/xuanhui-panelization-bom-r1.0.csv) · [CPL](xuanhui-panelization/production/xuanhui-panelization-cpl-r1.0.csv) | [位号](xuanhui-panelization/production/xuanhui-panelization-designators-r1.0.csv) · [IPC](xuanhui-panelization/production/xuanhui-panelization-netlist-r1.0.ipc) · [iBOM](xuanhui-panelization/bom/xuanhui-panelization-ibom-r1.0.html) | 92 |

| KiCad 工程 | 外形尺寸 | 层数 | 用途说明 |
| --- | --- | ---: | --- |
| [Hub 主控板](xuanhui-hub/xuanhui-hub.kicad_pro) | 84.5 × 23 mm | 4 | 主控、PD 协商、升压与双路恒流驱动 |
| [Bar 灯条](xuanhui-bar/xuanhui-bar.kicad_pro) | 99.5 × 24 mm | 2 | 单板冷暖各 15 颗 2835 并联，适配 2611 型材 |
| [Plug 转接板](xuanhui-plug/xuanhui-plug.kicad_pro) | 12 × 21 mm | 2 | 4 芯转接板，两个 Ø2.2 孔由板框定义 |
| [Panelization 拼板](xuanhui-panelization/xuanhui-panelization.kicad_pro) | 99.5 × 99 mm | 2 | 每拼 3 Bar + 2 Plug，铣槽连接桥分板 |

</details>

## 推荐投板工艺

| 工艺项 | Hub 主控板 1.0 | Panelization 拼板（含 Bar / Plug） |
| --- | --- | --- |
| **板材与层数** | FR-4，4 层 | FR-4，2 层 |
| **外形尺寸** | 84.5 × 23 mm | 99.5 × 99 mm |
| **成品板厚** | 1.6 mm | 1.6 mm |
| **层压结构与阻抗** | `JLC04161H-7628`（1.59 mm ± 10%），阻抗管控 ±20% | 常规双层（无需阻抗） |
| **铜厚** | 外层 1 oz，内层 0.5 oz | 外层 1 oz |
| **阻焊 / 字符颜色** | 绿色阻焊 / 白色字符 | 白色阻焊 / 黑色字符 |
| **过孔覆盖工艺** | **过孔塞孔（塞油墨）**（按 Gerber 文件过孔属性生产） | **过孔盖油**（按 Gerber 文件过孔属性生产） |
| **焊盘表面处理** | 无铅 OSP | 无铅 OSP |
| **其他选项** | 非半孔、无金属包边、无金手指斜边、全部线路测试 | 非半孔、无金属包边、无金手指斜边、全部线路测试 |

## 选购元件

[采购清单](xuanhui-bom.xlsx)按单板列用量，整灯支架、紧固件和线材在「结构与线束」表。另备扩散罩、堵头、绝缘导热材料、[桥架和控制盒](../mechanical/README.md)。具体型号见 [parts.csv](parts.csv)。

贴片表中立创编号留空的元件需自备或与工厂确认，包括灯珠、SW2 拨轮（TM-2024A）、Q1（AO3400）和 D1、D3、D4（SS56A，SMA 封装）。

### 灯珠选购与极性

买 3 V 的 2835 高显色灯珠（Ra ≥ 95），**2700 K 暖白和 5000 K 冷白各 120 颗**，另备损耗。默认方案建议正向压降 2.6–3.0 V、单颗额定功率至少 0.2 W，同色温尽量同批次、同分档。

下单前核对灯珠背面。灯板的 **1 脚是大焊盘，接阴极（负）**，尺寸 2.35 × 2.30 mm。2 脚是小焊盘，接阳极（正），尺寸 1.15 × 2.30 mm。每块灯板上，D1、D3 等奇数位装暖白，D2、D4 等偶数位装冷白，各 15 颗。

### 主控板贴装

| 位号 | 要求 |
| --- | --- |
| R1、R3 | 留空，不装 |
| R2、R4、Q1 | 分别装 0 Ω、4.7 kΩ、AO3400 |
| R19、R20 | 分别装 261 kΩ、10 kΩ |
| R13、R18 | 各 0.2 Ω，1206，1 W。首次制作建议保留默认配置 |
| C6、C15、C24、C30、C34 等 | 按清单选 50 V 耐压，勿用低耐压器件替代 |

核对电解电容、二极管和芯片方向，再检查有无相邻引脚连锡。试装外壳时确认 USB-C 插头能插到底。

## 焊接与接线

> **全程断电。** 若主控板曾通电，先断开所有电源，确认 C34 正端对地接近 0 V 才能焊接或插拔灯板。暖负和冷负必须分开，不能接在一起，也不能接地或接铝型材。

### 1. 排好 8 块灯板

从控制盒进线的**右外端**开始编号。右臂从外到内是 1、2、3、4 号，左臂从内到外是 5、6、7、8 号。只有 8 号板需要回接。

焊接时把每块板转到下图方向。**灯珠朝上，`WB+` 在上边，`CB−` 在下边。** 下文的“左端、右端”均按图中单块板的方向读。

> **图中 8 块板算一整串。** 首板是 1 号，末板是 8 号。跨臂的 4、5 号板之间只接四芯线，切勿在 4 号板回接。

![上半图是主控板和转接板的插口，下半图用虚线标出板间跳线与末板回接](../docs/images/xuanhui-wiring.svg)

### 2. 连接相邻灯板

每臂焊 3 处接缝。每处照表接 4 条线。外侧两条用短绝缘导线，内侧两条可用短线或锡桥。**4 号和 5 号之间留给跨接线。**

| 从上到下 | 前板右端 | 后板左端 |
| --- | --- | --- |
| 暖白直通 | TP4 | TP1 |
| 暖白灯组 | TP2 | TP3 |
| 冷白灯组 | TP7 | TP6 |
| 冷白直通 | TP8 | TP5 |

![焊好的两块灯板，接缝外侧两根短线，内侧两处锡桥](../docs/images/bar-solder.jpg)

实拍中早期灯板右端的 TP2 误印为 `W−`，实际为 `W+`。按焊盘位置和上表接线。

### 3. 装三块转接板

转接板元件朝上、J2 插口朝左时，右侧焊盘从上到下是 **TP4、TP3、TP2、TP1**。拼板上的两块转接板朝向相反，分开后先认插口。

| 转接板焊盘 | 右外端接 1 号板左端 | 右内端接 4 号板右端 | 左内端接 5 号板左端 |
| --- | --- | --- | --- |
| TP4 | TP1 | TP4 | TP1 |
| TP3 | TP3 | TP2 | TP3 |
| TP2 | TP6 | TP7 | TP6 |
| TP1 | TP5 | TP8 | TP5 |

**左外端不装转接板。** 只在 8 号板右端把 **TP4 接 TP2、TP7 接 TP8**，两组之间保持绝缘。

### 4. 用万用表核对两条线

两条都是 PH2.0 四芯线。以实测通断为准，不能只凭线色或商家标注判断。

| 位置 | 线束 | 按图中 J2 脚号核对 |
| --- | --- | --- |
| 主控板到右外端 | **50 cm 双头反向** | 主控板 1、2、3、4 脚依次通转接板 4、3、2、1 脚 |
| 两臂中央 | **10 cm 双头同向** | 两块转接板同号脚相通，4 号板到 5 号板的对应关系与相邻板一致 |

J2 的 5、6 脚用于固定，不接线束。逐段检查跳线通断，排除连锡、短路和灯珠反装。装入型材后再检查四条线路对铝型材绝缘。

**下一步**　保持灯板与主控板断开，先[烧录固件](../firmware/README.md#首次-usb-烧录)，再[组装整灯](../mechanical/lamp-400/README.md)。

## 重新导出生产文件

修改 KiCad 工程后，在仓库根目录运行以下命令。需要 KiCad 10+ 的 `kicad-cli` 与 Python 3.9+。

```sh
# 先导出到临时目录并输出 DRC 复核报告
out="$(mktemp -d)"
python3 scripts/export-production.py --review --output "$out"

# 覆盖更新各工程的 production/ 文件
python3 scripts/export-production.py
```

脚本会自动校验叠层、ERC/DRC、原理图与 PCB 装配一致性、`parts.csv` 及 `xuanhui-bom.xlsx` 的位号与用量。若同时重生成离线 iBOM，可使用 InteractiveHtmlBom 插件（需配置 `KICAD_PYTHON` 与 `IBOM` 路径）。

```sh
for pcb in "$PWD"/hardware/xuanhui-*/*.kicad_pcb; do
    INTERACTIVE_HTML_BOM_NO_DISPLAY=1 "$KICAD_PYTHON" "$IBOM" "$pcb" --use-ini --extra-data-file "$pcb" || exit 1
done
```

> 请保持项目封装库 [xuanhui.pretty](xuanhui.pretty/) 与各工程的相对路径不变。[Hub STEP](xuanhui-hub/xuanhui-hub-pcb-r1.0.step) 与 [Plug STEP](xuanhui-plug/xuanhui-plug-pcb-r1.0.step) 供[机械装配](../mechanical/README.md)定位引用。
