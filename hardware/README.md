# 玄晖硬件与生产文件

本目录包含 4 套 KiCad 工程与可直接投板的生产文件。每台整灯需 **1 块 Hub 主控板 + 8 块 Bar 2.0 灯板 + 3 块 Plug 转接板**；若按拼板打样（每拼含 3 块 Bar 和 2 块 Plug），做 3 拼即可得到 9 块 Bar 和 6 块 Plug，Hub 单独打板。

相关文档：[项目首页（焊接与组装）](../README.md) · [硬件架构与电气规格](../docs/hardware-guide.md)

## 生产文件索引

每行文件配套使用：Gerber ZIP 包含铜层、双面阻焊、丝印、锡膏、板框与钻孔文件；BOM / CPL 适配嘉立创贴片（顶面贴装、坐标单位 mm、角度 `[0°, 360°)`）；iBOM 下载后可离线交互式查看位号。

| 模块与修订 | 制板 | 贴片 | 复核 | 贴装数 |
| --- | --- | --- | --- | ---: |
| Hub 主控板 1.0 | [Gerber](xuanhui-hub/production/xuanhui-hub-gerber-r1.0.zip) | [BOM](xuanhui-hub/production/xuanhui-hub-bom-r1.0.csv) · [CPL](xuanhui-hub/production/xuanhui-hub-cpl-r1.0.csv) | [位号](xuanhui-hub/production/xuanhui-hub-designators-r1.0.csv) · [IPC](xuanhui-hub/production/xuanhui-hub-netlist-r1.0.ipc) · [iBOM](xuanhui-hub/bom/xuanhui-hub-ibom-r1.0.html) | 77 |
| Bar 灯条 2.0 | [Gerber](xuanhui-bar/production/xuanhui-bar-gerber-r2.0.zip) | [BOM](xuanhui-bar/production/xuanhui-bar-bom-r2.0.csv) · [CPL](xuanhui-bar/production/xuanhui-bar-cpl-r2.0.csv) | [位号](xuanhui-bar/production/xuanhui-bar-designators-r2.0.csv) · [IPC](xuanhui-bar/production/xuanhui-bar-netlist-r2.0.ipc) · [iBOM](xuanhui-bar/bom/xuanhui-bar-ibom-r2.0.html) | 30 |
| Plug 转接板 1.0 | [Gerber](xuanhui-plug/production/xuanhui-plug-gerber-r1.0.zip) | [BOM](xuanhui-plug/production/xuanhui-plug-bom-r1.0.csv) · [CPL](xuanhui-plug/production/xuanhui-plug-cpl-r1.0.csv) | [位号](xuanhui-plug/production/xuanhui-plug-designators-r1.0.csv) · [IPC](xuanhui-plug/production/xuanhui-plug-netlist-r1.0.ipc) · [iBOM](xuanhui-plug/bom/xuanhui-plug-ibom-r1.0.html) | 1 |
| Panelization 拼板 1.0 | [Gerber](xuanhui-panelization/production/xuanhui-panelization-gerber-r1.0.zip) | [BOM](xuanhui-panelization/production/xuanhui-panelization-bom-r1.0.csv) · [CPL](xuanhui-panelization/production/xuanhui-panelization-cpl-r1.0.csv) | [位号](xuanhui-panelization/production/xuanhui-panelization-designators-r1.0.csv) · [IPC](xuanhui-panelization/production/xuanhui-panelization-netlist-r1.0.ipc) · [iBOM](xuanhui-panelization/bom/xuanhui-panelization-ibom-r1.0.html) | 92 |

## 采购 BOM 与选型提示

- **完整采购清单**：[xuanhui-bom.xlsx](xuanhui-bom.xlsx) 汇总了 Hub / Bar / Plug 单板明细与「结构与线束」整机清单（含参考单价与链接，首台元器件及结构件估算约 ¥104，不含 PCB 打板、运费、3D 打印件与电源）。
- **元器件规格与料号**：详细立创编号与参数核对备注见 [parts.csv](parts.csv)。
- **需自购/留意的器件**：
  - **自购件**（贴片 BOM 中立创编号留空）：2835 灯珠（见[灯珠选购说明](../README.md#2835-灯珠选购与极性核对)）、SW2（TM-2024A 二档拨轮开关）、Q1（AO3400）、D1/D3/D4（SS56A，SMA 封装）。
  - **U2（TS3USB221ARSER）**：BOM 链接为立创 `C128396`，价格较高，建议多渠道比价。
  - **J1（KH-TYPE-C-16P，C709357）**：沿用既有 XKB 封装，前排壳脚中心距板边 1.425 mm（相对厂家推荐外伸 1.175 mm），装入控制板外壳时请确认插头插拔顺畅。
  - **Y1（40 MHz / 10 pF，C49304716）**：扬兴 ±20 ppm，如遇缺货可用星通时频 `C7301963`（±30 ppm）替代。
  - **功率器件**：采购 L2–L5 电感与 C34 电解电容时，请确保饱和电流、温升电流与耐压（50 V）符合 [parts.csv](parts.csv) 规格。

## 板卡规格与投板工艺

| KiCad 工程 | 外形尺寸 | 层数 | 用途说明 |
| --- | --- | ---: | --- |
| [Hub 主控板](xuanhui-hub/xuanhui-hub.kicad_pro) | 84.5 × 23 mm | 4 | 主控、PD 协商、升压与双路恒流驱动 |
| [Bar 灯条](xuanhui-bar/xuanhui-bar.kicad_pro) | 99.5 × 24 mm | 2 | 单板冷暖各 15 颗 2835 并联，适配 2611 型材 |
| [Plug 转接板](xuanhui-plug/xuanhui-plug.kicad_pro) | 12 × 21 mm | 2 | 4 芯转接板，两个 Ø2.2 孔由板框定义 |
| [Panelization 拼板](xuanhui-panelization/xuanhui-panelization.kicad_pro) | 99.5 × 99 mm | 2 | 每拼 3 Bar + 2 Plug，铣槽连接桥分板 |

### 推荐投板工艺

以下为实测通过审核的嘉立创投板工艺参数（打样时 Hub 单独投板，Bar 与 Plug 直接使用 Panelization 拼板）：

| 工艺项 | Hub 主控板 1.0 | Panelization 拼板（含 Bar / Plug） |
| --- | --- | --- |
| **板材与层数** | FR-4，4 层 | FR-4，2 层 |
| **外形尺寸** | 84.5 × 23 mm | 99.5 × 99 mm |
| **成品板厚** | 1.6 mm | 1.6 mm |
| **层压结构与阻抗** | `JLC04161H-7628`（1.59 mm ± 10%），阻抗管控 ±20%（免费） | 常规双层（无需阻抗） |
| **铜厚** | 外层 1 oz，内层 0.5 oz | 外层 1 oz |
| **阻焊 / 字符颜色** | 绿色阻焊 / 白色字符 | 白色阻焊 / 黑色字符 |
| **过孔覆盖工艺** | **过孔塞孔（塞油墨）**（按 Gerber 文件过孔属性生产） | **过孔盖油**（按 Gerber 文件过孔属性生产） |
| **焊盘表面处理** | 无铅 OSP | 无铅 OSP |
| **其他选项** | 非半孔、无金属包边、无金手指斜边、全部线路测试 | 非半孔、无金属包边、无金手指斜边、全部线路测试 |

### Hub 关键位号核对

| 位号 | 实装要求 | 说明 |
| --- | --- | --- |
| R1、R3 | **不装（DNP）** | 专用无锡膏封装 |
| R2、Q1 | 0 Ω、AO3400（均装） | 保留 GPIO6 开漏控制与 `CH224_PG` 关断路径 |
| R4 | 4.7 kΩ（装） | 下拉 `USB_SEL`，USB 默认直连 ESP32-C3 |
| R19、R20 | 261 kΩ、10 kΩ | 升压反馈，典型母线约 33.31 V |
| R13、R18 | 默认 0.2 Ω（1206，1 W） | PT4115E 采样电阻，默认约 **24 W**；可调小 `Rcs` 提升至约 **36 W** |
| C2/C6/C8/C14–16/C18/C24/C30/C32–33/C35/C37 | 100 nF **50 V**（0402 X7R） | 13 颗共用 `C960916`，切勿用低耐压替代母线侧电容 |
| C5、C17、C19 | 22 µF 10 V（0603） | 3.3 V 电源滤波 |

### Bar、Plug 与拼板要点

- **Bar 2.0**：D1–D30 奇数位号为 2700 K 暖白、偶数位号为 5000 K 冷白；早期旧板右端 `TP2` 可能误印 `W−`，实际为暖白阳极 `W+`。
- **Plug**：J2 的 5、6 脚仅作机械固定（标记 NC，不接地），Hub 上对应固定脚接 GND；外部四芯线束只用 1–4 脚。
- **拼板**：3 块 Bar 依次无后缀及带 `_2`、`_3` 后缀；两块 Plug 方向相反，分别带 `_4`、`_5` 后缀，子板网络相互独立。

## 重新导出生产文件

如需修改 KiCad 工程并重导生产文件，在仓库根目录运行（需 KiCad 10+ 的 `kicad-cli` 与 Python 3.9+）：

```sh
# 先导出到临时目录并输出 DRC 复核报告
out="$(mktemp -d)"
python3 scripts/export-production.py --review --output "$out"

# 覆盖更新各工程的 production/ 文件
python3 scripts/export-production.py
```

脚本会自动校验叠层、ERC/DRC、原理图与 PCB 装配一致性、`parts.csv` 及 `xuanhui-bom.xlsx` 的位号与用量。若同时重生成离线 iBOM，可使用 InteractiveHtmlBom 插件（需配置 `KICAD_PYTHON` 与 `IBOM` 路径）：

```sh
for pcb in "$PWD"/hardware/xuanhui-*/*.kicad_pcb; do
    INTERACTIVE_HTML_BOM_NO_DISPLAY=1 "$KICAD_PYTHON" "$IBOM" "$pcb" --use-ini --extra-data-file "$pcb" || exit 1
done
```

> 请保持项目封装库 [xuanhui.pretty](xuanhui.pretty/) 与各工程的相对路径不变。[Hub STEP](xuanhui-hub/xuanhui-hub-pcb-r1.0.step) 与 [Plug STEP](xuanhui-plug/xuanhui-plug-pcb-r1.0.step) 供[机械装配](../mechanical/README.md)定位引用。
