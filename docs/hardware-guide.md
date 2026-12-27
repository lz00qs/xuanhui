# 电路与引脚参考

[备料与接线](../hardware/README.md) · [主控板原理图](../hardware/xuanhui-hub/xuanhui-hub.kicad_sch) · [首次点灯](user-guide.md#2-首次点灯与功率配置)

## 板级调试安全须知

- **先断电，再动手。** 即使升压关闭，USB 输入仍可经 L4、D4 到达 C34 和灯板正极。焊接、插拔灯板或移动探头前，断开所有电源，用万用表确认 C34 正端对 GND 接近 0 V。
- 输入和母线电容按[贴装要求](../hardware/README.md#主控板贴装)选型。若 C34 电压达到 [TPS55340 的推荐输出上限 38 V](https://www.ti.com/lit/ds/symlink/tps55340.pdf#page=4)，或出现异响、局部异常亮、明显过热，立即断电排查。
- 使用已补偿的 10× 高阻探头。示波器地夹只能接板上 GND，不能接灯负端、开关节点或采样电阻高端。

## 电源与灯板

1. **USB-C 输入**　J1 接电源，U1（CH224Q）协商 USB PD 固定档。主控 U4 为 ESP32-C3-FH4，Flash 容量 4 MB。
2. **升压**　U7（TPS55340）的反馈电阻 R19、R20 分别为 261 kΩ、10 kΩ。按典型参考电压计算，母线约为 `1.229 × (1 + 261/10) = 33.31 V`。板上网络名为 `+36V`，实际电压在 C34 测量。
3. **恒流驱动**　U5、U6（PT4115E）分别驱动暖白和冷白。R13、R18 默认各 0.2 Ω，单路约 1 A。8 块灯板串联，每块板上同色温的 15 颗灯珠并联。默认整灯满亮输入实测约 24 W。

改装样机曾测到约 36 W。调小采样电阻会增大电流，需重新核算灯珠、电感、电源和散热余量，实测温升和[整机功率](user-guide.md#2-首次点灯与功率配置)。控制台的功率设置只用于限制输出。

## 引脚与实装配置

| 功能 | 引脚 / 器件 | 接线与约束 |
| --- | --- | --- |
| USB 数据与调试 | GPIO18 / GPIO19，GPIO5（`USB_SEL`） | R4 下拉 `USB_SEL`，R5 下拉 U2（TS3USB221ARSER）的 `OE`，USB D± 默认直连 ESP32-C3 USB Serial/JTAG，固件不重配这组引脚。 |
| CH224Q I²C | GPIO8（SCL），GPIO3（SDA） | 7 位地址 `0x22` / `0x23`，R7/R8 外部上拉，100 kHz；R6 = 24 kΩ 使芯片上电默认请求 12 V。 |
| 升压使能 | GPIO6（`+36V_EN_R`）→ R2 → U7 `EN` | **仅允许开漏拉低或释放，严禁推挽拉高。** Q1 受 `CH224_PG` 控制可拉低 EN；PG 未直连 MCU，EN 回读高仅表示使能线释放，不代表升压输出已建立。升压期间仅启用 GPIO6 片内弱上拉。 |
| 暖白 DIM | GPIO10（`W_PWM`）→ U5 `DIM` | 暖白 **2700 K**，R21 外部下拉。 |
| 冷白 DIM | GPIO7（`C_PWM`）→ U6 `DIM` | 冷白 **5000 K**，R22 外部下拉。 |
| SW2 拨轮开关 | GPIO2（左）、GPIO1（中）、GPIO0（右） | 按成品方向，左键朝 USB-C（PCB 网络 `RightPush`）、中键 `MidPush`、右键远离 USB-C（PCB 网络 `LeftPush`）。按下接地，运行期上拉输入、低有效。等待蓝牙确认时中键同意，朝 USB-C 拨动拒绝。 |
| SW1 下载 / 配对键 | GPIO9（`BOOT`） | 按下接地、低有效。上电按住进入 ROM 下载模式。正常启动后见[按键操作](user-guide.md#3-实体按键操作)。 |
| 环境光传感器 | D2（ALS-PT19-315C） | 位于控制板顶面，外壳顶板对应区域为无开窗透明顶板。 |

> **启动时**　GPIO2、GPIO8、GPIO9 参与 ESP32-C3 启动绑带采样。需要按住 SW1（GPIO9）上电进入下载模式时，切勿同时拨动 SW2 左键（GPIO2，朝 USB-C）。

Hub J2 的 1–4 脚依次为 `CLED− / CLED+ / WLED− / WLED+`，Plug J2 顺序相反。5、6 脚在 Hub 上接地，在 Plug 上悬空。[板座端视与跳线图](../hardware/README.md#焊接与接线)

## USB PD 与调光

- [协商策略](../firmware/main/pd-policy.c)只考虑 5、9、12、15、20 V 固定档。整机输入上限 **3 A**，超过 3 A 的档位整档跳过。优先选功率最高的合规档，同功率选更高电压。
- 板上没有独立的入口电压、电流采样。固件取标称电流和 CH224Q 寄存器 `0x50` 回读电流中的较小值，乘请求电压，再留出 10% 余量。5 V 和 9 V 只允许维护。[限亮计算](http-api.md#post-apilamp-power)
- 两路 PWM 共用 2 kHz、13 位计时器，每周期 8192 个计数。暖路靠周期起点，冷路靠终点，避免脉冲重叠。亮度经 Gamma 2.2 转换，按倒色温分配冷暖比例，经功率限制后量化。
- 单路非零脉冲最短约 5 µs（82 个计数）。更低亮度时，在 16 个周期中分散发送最小脉冲，降低平均输出。

## 器件资料参考

- [沁恒 CH224 数据手册 V2.1](https://datasheet.lcsc.com/datasheet/pdf/4f12eebccb4eda2c0038806df0155265.pdf?productCode=C46061833#page=5) · [TI USB PD Power Negotiations (SLVA842)](https://www.ti.com/lit/an/slva842/slva842.pdf#page=5)
- [TI TPS55340 数据手册](https://www.ti.com/lit/ds/symlink/tps55340.pdf#page=10) · [PT4115E 数据手册](https://xonstorage.z8.web.core.windows.net/pdf/4138022_PT4115EE89E_link.pdf#page=4) · [TI TS3USB221A 数据手册](https://www.ti.com/lit/ds/symlink/ts3usb221a.pdf#page=3)
- [ESP32-C3 硬件设计指南](https://docs.espressif.com/projects/esp-hardware-design-guidelines/en/latest/esp32c3/schematic-checklist.html) · [ESP-IDF LEDC 外设文档](https://docs.espressif.com/projects/esp-idf/en/stable/esp32c3/api-reference/peripherals/ledc.html) · [ESP32-C3 技术参考手册](https://documentation.espressif.com/esp32-c3_technical_reference_manual_en.pdf)
