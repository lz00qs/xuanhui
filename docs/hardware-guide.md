# 玄晖硬件指南与电气规格

本文整理 [Hub 主控板](../hardware/xuanhui-hub/xuanhui-hub.kicad_pro)与 [Bar 灯条](../hardware/xuanhui-bar/xuanhui-bar.kicad_pro) 的实装接线、引脚定义、调光驱动、USB PD 功率约束与板级安全要求，供硬件复刻与固件开发对照。

打板与贴片请先读[生产文件索引](../hardware/README.md)及[待确认清单](verification.md)。灯板、端部 Plug 与双臂线束见[装配与接线图](assembly.md)。文中的电流、母线电压为设计估算，实测数据填写在[首次标定记录](calibration.md)中。

## 系统链路

1. **输入受电**：USB-C 经 U1（CH224Q）通过 CC1/CC2 协商 USB PD 固定电压档位（5 / 9 / 12 / 15 / 20 V）。
2. **升压母线**　U7（TPS55340）将 VBUS 升压至驱动母线。8 串样板使用 [R19 = 261 kΩ](https://item.szlcsc.com/174271.html)、R20 = 10 kΩ。按 [TI 手册第 7.3.4 节](https://www.ti.com/lit/ds/symlink/tps55340.pdf#page=10)，典型稳压值为 1.229 V × (1 + 261 / 10) ≈ **33.31 V**。PCB 网络名沿用 `+36V`，实际电压以 C34 两端测量为准。
3. **双路恒流调光**：U5、U6（PT4115EE89E）分别驱动暖白与冷白灯串，按 R13 = R18 = 0.2 Ω 估算每路导通电流约 1 A。
4. **灯板负载**　V2.0 单板含 30 颗灯珠（冷暖各 15 颗并联），8 块灯板同色串联。按每路导通 1 A 理想均分，每颗约 66.7 mA。[选购 2835 灯珠](assembly.md#选购灯珠)时建议 Ra ≥ 95、正向压降 2.6–3.0 V、单颗额定功率 ≥ 0.2 W，核对焊盘极性、分流和散热。
5. **主控与交互**：U4（ESP32-C3-FH4，4 MB Flash）负责 CH224Q I²C 协商、功率预算、PWM/PDM 调光、SW1/SW2 按键、离线 Web 控制台、HomeKit 与 OTA。

## 引脚与实装接线

以当前 [Hub 原理图](../hardware/xuanhui-hub/xuanhui-hub.kicad_sch)、[PCB](../hardware/xuanhui-hub/xuanhui-hub.kicad_pcb) 和实装配置为准：

| 功能 | 引脚 / 器件 | 接线与约束 |
| --- | --- | --- |
| USB 数据与调试 | GPIO18 / GPIO19，GPIO5（`USB_SEL`） | 实装 **R4 已焊、R3 未焊**。R4 下拉 `USB_SEL`，R5 下拉 U2（TS3USB221ARSER）的 `OE`，USB D± 默认直连 ESP32-C3 USB Serial/JTAG。固件不重配这组引脚。 |
| CH224Q I²C | GPIO8（SCL），GPIO3（SDA） | 7 位地址 `0x22` / `0x23`，R7/R8 外部上拉，100 kHz。R6 = 24 kΩ 使芯片上电默认请求 12 V（能否获得取决于适配器）。 |
| 升压使能 | GPIO6（`+36V_EN_R`）→ R2 → U7 `EN` | **仅允许开漏拉低或释放，严禁推挽拉高。** Q1（AO3400）受 `CH224_PG` 控制并可拉低 EN。PG 未直连 MCU，EN 回读高仅代表使能线释放，不代表升压输出已建立。8 串样板中 R1 断开、R2 连通，仅在升压期间启用 GPIO6 片内弱上拉。 |
| 暖白 DIM | GPIO10（`W_PWM`）→ U5 `DIM` | 暖白 **2700 K**，R21 下拉。 |
| 冷白 DIM | GPIO7（`C_PWM`）→ U6 `DIM` | 冷白 **5000 K**，R22 下拉。 |
| SW2 拨轮开关 | GPIO2（左）、GPIO1（中）、GPIO0（右） | 按**成品方向**：左键朝 USB-C（PCB 网络名 `RightPush`）、中键 `MidPush`、右键远离 USB-C（PCB 网络名 `LeftPush`）。按下接地，运行期上拉输入、低有效。 |
| SW1 复位 / 下载键 | GPIO9（`BOOT`） | 按下接地，运行期低有效。上电时按住进入 ROM 下载模式；正常运行时按住 8–13 秒并松开执行恢复出厂。 |
| 环境光传感器 | D2 | 位于控制板顶面，外壳顶板对应区域保持无开窗透光。 |

> **启动绑带注意**：GPIO2、GPIO8、GPIO9 参与 ESP32-C3 上电启动绑带采样。需要按住 SW1（GPIO9）进入下载模式时，切勿同时拨动 SW2 左键（GPIO2，朝 USB-C）。

**灯板接口**　Hub J2 的 1–4 脚依次为 CLED−、CLED+、WLED−、WLED+，Plug J2 则依次为 WLED+、WLED−、CLED+、CLED−。按实际串段测通断，不能默认同号直通。Bar 的 TP2 接 W+，TP3 接 W−。R1、R3 不装，R2 为 0 Ω，R4 为 4.7 kΩ，Q1 保留。旧板若有实装差异，先核对再上电。

## USB PD 与 3 A 输入约束

> **输入母座 J1** 采用[金航标 KH-TYPE-C-16P](https://item.szlcsc.com/747093.html)。[厂家资料](https://www.kinghelm.com.cn/newDetail/19269)和立创商品页标注 30 V，按[图纸](https://atta.szlcsc.com/upload/public/pdf/source/20261012/8EEE7842CBD56F0BF0E3E4707E4F919D.pdf)的 3 A 上限核算。R6 使 CH224Q 上电默认请求 12 V。上电前请[核对实装母座和插接深度](verification.md#2-采购焊接和装配前请确认)。

- **整机电流红线**：以 USB-C 入口 **3 A** 为整机输入上限（含主控、Wi-Fi 与升压转换损耗）。
- **选档策略**：仅使用 5 / 9 / 12 / 15 / 20 V 固定 PDO；不启用 EPR、PPS、AVS 或模拟 eMarker。标称电流超过 3000 mA 的档位整档剔除（CH224Q 公开寄存器无独立 RDO 电流写口，禁止把 20 V / 5 A 软件截断为 3 A 使用）。合规档按额定功率降序排列，优先满足 ≥30 W，同功率优先选较高电压以降低输入电流。
- **预算与测量**　板上缺少独立 VBUS 电压和整机入口电流采样。请求电压（`requested_mv`）与芯片回读的可用电流（`0x50`，50 mA/步）只用于估算预算。即使保留 10% 余量，也要用仪表核对实际档位与 3 A 输入约束。
- **[8 串样板固件](../firmware/main/sample-8s.c)**（`-DXH_8S_SAMPLE=ON`）在其他准入检查通过时，允许 `inferred`、`ambiguous`、`unproven` 参与估算。请求 5 / 9 V 仅开放维护，请求 12 / 15 / 20 V 时以请求电压乘以 PDO 标称电流和回读可用电流中的较小值，再取 90%。用[功率配置与预算](http-api.md)计算 PWM 上限。电压未证实时也可能点亮，台架应独立限流。
- **[普通保护版](../firmware/main/power-policy.c)**（默认构建）在没有安全电压下界时禁灯。各档位标定表默认未核准（`verified = false`），保持禁灯直至完成仪表标定并在 [power.c](../firmware/main/power.c) 中逐档填入实测参数。

## 调光与驱动规格

- **载波与分辨率**：两路 LEDC 共享低速定时器，2 kHz、13 bit（周期 `P = 8192`，单计数约 `0.061 µs`）。
- **错相输出**：暖路从计数 `0` 起步，冷路锚定周期末端（`8192 − cool`），避免两路数字脉冲重叠；换色时逐帧检查新旧帧锁存交错。
- **亮度与混光曲线**：在感知亮度域按单调时钟插值，对总亮度应用一次 Gamma 2.2，再按倒色温 `(1/2700 − 1/T) / (1/2700 − 1/5000)` 分配冷暖占比，随后经功率预算同比缩放并量化。
- **低亮脉冲密度调制（8 串样板）**：单路非零脉冲下限设为 5 µs（82 计数）；当低亮混光中弱路平均需求低于 82 计数时，在 16 个载波周期内通过定时器溢出中断均匀分配最小脉冲，消除低亮端点的大幅色阶跳变。

## 板级调试安全须知

- **母线残压**：即使 U7 升压已关闭，VBUS 仍可通过 `L4 → D4 → C34` 路径到达母线与灯板正极端子。拔插灯板、焊接或移动探头前，务必断开全部电源并用万用表确认 C34 正端对 GND 接近 0 V。
- **耐压与保护上限**：确认 VBUS 侧电容（C6、C24）与母线侧电容（C15、C30）耐压 ≥50 V。U7 推荐输出上限 38 V，若实测 C34 达到 38 V、出现异响、局部异常亮或明显过热，立即断电。
- **示波器接线**：使用已补偿的 10× 高阻探头，所有地夹仅接板上 `GND`，严禁夹在灯负端（`WLED-` / `CLED-`）、开关节点（`SW`）或采样电阻高端。

## 器件资料参考

- [沁恒 CH224 数据手册 V2.1（第 5–7 页）](https://datasheet.lcsc.com/datasheet/pdf/4f12eebccb4eda2c0038806df0155265.pdf?productCode=C46061833#page=5)
- [TI USB PD Power Negotiations (SLVA842)](https://www.ti.com/lit/an/slva842/slva842.pdf#page=5)
- [TI TS3USB221A 数据手册](https://www.ti.com/lit/ds/symlink/ts3usb221a.pdf#page=3)
- [TI TPS55340 数据手册](https://www.ti.com/lit/ds/symlink/tps55340.pdf#page=10)
- [PT4115E 数据手册](https://xonstorage.z8.web.core.windows.net/pdf/4138022_PT4115EE89E_link.pdf#page=4)
- [ESP32-C3 硬件设计指南（原理图与绑带检查）](https://docs.espressif.com/projects/esp-hardware-design-guidelines/en/latest/esp32c3/schematic-checklist.html)
- [ESP-IDF LEDC 外设文档](https://docs.espressif.com/projects/esp-idf/en/stable/esp32c3/api-reference/peripherals/ledc.html) · [ESP32-C3 技术参考手册](https://documentation.espressif.com/esp32-c3_technical_reference_manual_en.pdf)
