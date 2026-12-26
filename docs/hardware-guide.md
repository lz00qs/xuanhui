# 硬件架构与电气规格

本文整理 [Hub 主控板](../hardware/xuanhui-hub/xuanhui-hub.kicad_pro)与 [Bar 灯条](../hardware/xuanhui-bar/xuanhui-bar.kicad_pro) 的系统链路、引脚定义、调光规格、功率约束与安全须知，供硬件复刻与固件开发对照。打板与元器件采购见 [hardware/README.md](../hardware/README.md)，整灯装配接线见[项目首页](../README.md#二焊接与接线教程)。

## 系统链路

1. **USB-C 受电**：J1（KH-TYPE-C-16P）经 U1（CH224Q）通过 CC1/CC2 协商 USB PD 固定档位（5 / 9 / 12 / 15 / 20 V）。
2. **升压母线**：U7（TPS55340）将 VBUS 升压至 LED 驱动母线。R19 = 261 kΩ、R20 = 10 kΩ，按数据手册典型稳压值为 $1.229\text{ V} \times (1 + 261/10) \approx 33.31\text{ V}$（PCB 网络名沿用 `+36V`，实际电压以 C34 实测为准）。
3. **双路恒流调光**：U5、U6（PT4115EE89E）分别驱动暖白与冷白灯串。默认采样电阻 R13 = R18 = 0.2 Ω，单路恒流约 1 A，8 串灯板实测整机满亮功率约 **24 W**。
   - **功率扩展（可达 36 W）**：PT4115E 输出电流满足 $I_{\text{out}} = 0.2\text{ V} / R_{\text{cs}}$，如需更高亮度，可通过减小采样电阻 `R13 / R18`（约 0.13 Ω）将整机功率提升至约 **36 W**。实机已验证在 36 W 下散热表现正常；改装时请确保灯珠、电感额定电流留有余量，选用支持 15 V / 20 V 的 PD 电源（满足 3 A 输入红线），并在 Web 控制台同步更新满亮功率配置。
4. **灯板负载**：Bar 2.0 单板含 30 颗 2835 灯珠（2700 K 与 5000 K 各 15 颗并联），8 块串联组成整灯。
5. **主控与交互**：U4（ESP32-C3-FH4，4 MB Flash）负责 CH224Q I²C 协商、动态功率预算、PWM/PDM 调光、SW1/SW2 按键、离线 Web 控制台、HomeKit 与 OTA。

## 引脚与实装配置

以当前 [Hub 原理图](../hardware/xuanhui-hub/xuanhui-hub.kicad_sch)与实装 BOM 为准（**R1、R3 不装；R2 = 0 Ω、R4 = 4.7 kΩ、Q1 = AO3400、R19 = 261 kΩ、R20 = 10 kΩ**）：

| 功能 | 引脚 / 器件 | 接线与约束 |
| --- | --- | --- |
| USB 数据与调试 | GPIO18 / GPIO19，GPIO5（`USB_SEL`） | R4 下拉 `USB_SEL`，R5 下拉 U2（TS3USB221ARSER）的 `OE`，USB D± 默认直连 ESP32-C3 USB Serial/JTAG，固件不重配这组引脚。 |
| CH224Q I²C | GPIO8（SCL），GPIO3（SDA） | 7 位地址 `0x22` / `0x23`，R7/R8 外部上拉，100 kHz；R6 = 24 kΩ 使芯片上电默认请求 12 V。 |
| 升压使能 | GPIO6（`+36V_EN_R`）→ R2 → U7 `EN` | **仅允许开漏拉低或释放，严禁推挽拉高。** Q1 受 `CH224_PG` 控制可拉低 EN；PG 未直连 MCU，EN 回读高仅表示使能线释放，不代表升压输出已建立。升压期间仅启用 GPIO6 片内弱上拉。 |
| 暖白 DIM | GPIO10（`W_PWM`）→ U5 `DIM` | 暖白 **2700 K**，R21 外部下拉。 |
| 冷白 DIM | GPIO7（`C_PWM`）→ U6 `DIM` | 冷白 **5000 K**，R22 外部下拉。 |
| SW2 拨轮开关 | GPIO2（左）、GPIO1（中）、GPIO0（右） | 按成品方向，左键朝 USB-C（PCB 网络 `RightPush`）、中键 `MidPush`、右键远离 USB-C（PCB 网络 `LeftPush`）。按下接地，运行期上拉输入、低有效。等待蓝牙确认时中键同意，朝 USB-C 拨动拒绝。 |
| SW1 下载 / 复位键 | GPIO9（`BOOT`） | 按下接地、低有效。上电按住进入 ROM 下载模式。正常启动满 3 秒后按住 3–5 秒再松开可进入配对模式。要[恢复出厂](user-guide.md#6-离线维护热点与恢复出厂)，先关灯并松手，再按住至少 10 秒，五闪后松开。 |
| 环境光传感器 | D2（ALS-PT19-315C） | 位于控制板顶面，外壳顶板对应区域为无开窗透明顶板。 |

> **启动绑带提醒**：GPIO2、GPIO8、GPIO9 参与 ESP32-C3 启动绑带采样。需要按住 SW1（GPIO9）上电进入下载模式时，切勿同时拨动 SW2 左键（GPIO2，朝 USB-C）。

**灯板接口（J2）**：Hub J2 的 1–4 脚依次为 `CLED− / CLED+ / WLED− / WLED+`，Plug J2 依次为 `WLED+ / WLED− / CLED+ / CLED−`，两端使用反向线连接，详见[项目首页接线说明](../README.md#1-整机串联路径与-j2-板座定义)。

## USB PD 与 3 A 输入约束

- **整机电流红线**：USB-C 入口（J1 额定 30 V / 3 A）以 **3 A** 为整机上限，包含主控、Wi-Fi 与升压转换损耗。
- **固定档选档策略**：仅使用 5 / 9 / 12 / 15 / 20 V 固定 PDO，不启用 EPR、PPS、AVS 或模拟 eMarker。标称电流超过 3000 mA 的档位整档剔除（CH224Q 无独立 RDO 电流写口，禁止把 20 V / 5 A 软件截断使用）。合规档按功率降序排列，优先满足 ≥ 30 W，同功率优先选更高电压以降低输入电流。
- **供电预算估算**：控制板无独立 VBUS 电压/电流采样，固件基于请求档位电压、PDO 标称电流与 CH224Q 寄存器 `0x50` 回读可用电流（50 mA/步）取较小值并扣除 10% 余量估算可用输入预算。
  - **灯具固件**　5 V / 9 V 仅用于配网、配置与 OTA。12 / 15 / 20 V 在准入检查通过且用户配置了灯具功率后允许常规开灯，预算不足时按比例自动限亮。未配置功率时，只有配对和复位提示灯效可按满亮 36 W 保守计算预算，提示亮度上限为 10%。

## 调光与驱动规格

- **载波与分辨率**：两路 LEDC 共享低速定时器，2 kHz、13-bit（周期 `P = 8192`，单计数约 `0.061 µs`）。
- **错相防重叠**：暖路从计数 `0` 起步，冷路锚定周期末端（`8192 − cool`），避免两路 PWM 脉冲重叠，换色时逐帧检查跨周期锁存交错。
- **亮度与色温曲线**：在感知亮度域按单调时钟平滑插值，应用 Gamma 2.2，再按倒色温 `(1/2700 − 1/T) / (1/2700 − 1/5000)` 分配冷暖占比，经功率预算同比缩放后量化。
- **低亮 PDM**：单路非零脉冲下限设为 5 µs（82 计数）；当低亮混光中弱路平均需求低于 82 计数时，在 16 个载波周期内通过定时器溢出中断均匀分配最小脉冲，消除低亮端点的明显色阶跳变。

## 板级调试安全须知

- **母线残压**：即使 U7 升压关闭，VBUS 仍可通过 `L4 → D4 → C34` 路径到达母线和灯板正极。拔插灯板、焊接或移动探头前，请断开全部电源并用万用表确认 C34 正端对 GND 接近 0 V。
- **耐压与保护上限**：确认 VBUS 侧电容（C6、C24）与母线侧电容（C15、C30）耐压 ≥ 50 V。U7 推荐输出上限 38 V，调试中若实测 C34 达到 38 V、出现异响、灯珠局部异常亮或明显过热，立即断电排查。
- **示波器接线**：使用已补偿的 10× 高阻探头，所有地夹仅接板上 `GND`，严禁夹在灯负端（`WLED−` / `CLED−`）、开关节点（`SW`）或采样电阻高端。

## 器件资料参考

- [沁恒 CH224 数据手册 V2.1](https://datasheet.lcsc.com/datasheet/pdf/4f12eebccb4eda2c0038806df0155265.pdf?productCode=C46061833#page=5) · [TI USB PD Power Negotiations (SLVA842)](https://www.ti.com/lit/an/slva842/slva842.pdf#page=5)
- [TI TPS55340 数据手册](https://www.ti.com/lit/ds/symlink/tps55340.pdf#page=10) · [PT4115E 数据手册](https://xonstorage.z8.web.core.windows.net/pdf/4138022_PT4115EE89E_link.pdf#page=4) · [TI TS3USB221A 数据手册](https://www.ti.com/lit/ds/symlink/ts3usb221a.pdf#page=3)
- [ESP32-C3 硬件设计指南](https://docs.espressif.com/projects/esp-hardware-design-guidelines/en/latest/esp32c3/schematic-checklist.html) · [ESP-IDF LEDC 外设文档](https://docs.espressif.com/projects/esp-idf/en/stable/esp32c3/api-reference/peripherals/ledc.html) · [ESP32-C3 技术参考手册](https://documentation.espressif.com/esp32-c3_technical_reference_manual_en.pdf)
