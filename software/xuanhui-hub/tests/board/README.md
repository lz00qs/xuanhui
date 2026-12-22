# 阶段 1 · 板级驱动验收

本项验收使用玄晖普通版，断开灯板。当前五档均未标定，按键可改变灯控目标和记忆，EN 仍应保持低电平。非零占空比仅在主机模拟中检查。**SW1 已有恢复出厂功能，正常运行时只短按。** 带载试验版和 SW2 样板版另按各自的验收步骤操作。

## 可重复检查

在 `software/xuanhui-hub/` 下执行以下命令。主机测试需要 C11 编译器，无需连接设备。

```sh
sh tests/board/run.sh
source "$HOME/.espressif/tools/activate_idf_v6.1.sh"
idf.py -B build build
python -m esptool --chip esp32c3 image-info build/xuanhui-hub.bin
python "$IDF_PATH/components/partition_table/gen_esp32part.py" build/partition_table/partition-table.bin
```

核对应用描述符中的工程名为 `xuanhui-hub`，镜像校验通过。首次迁移应按[固件说明](../../README.md)通过 USB 烧录普通版。记录本次版本和 ELF SHA-256，以下历史测量未经迁移后实板复测。

- 测试直接编译 `main/board.c`，用模拟 GPIO、LEDC 和日志检查输出使能前的低电平预置、开漏回读、引脚映射、按键抖动和启动按住。每个故障用例从独立进程启动，包括第二路已切换引脚后才报错的情形。
- 两路共用低速定时器 0，目标 2 kHz、13 bit。普通版限定每路为 0–8191，合计不超过 8192，任一路越界整组拒绝，原值保持。只有明确释放 EN 且回读高，才允许写非零值。读回高不能证明升压已稳定。参见 [ESP-IDF LEDC 说明](https://docs.espressif.com/projects/esp-idf/en/stable/esp32c3/api-reference/peripherals/ledc.html)。
- 板级初始化失败时，驱动尝试重新拉低 EN 并把两个 DIM 切回普通 GPIO 低电平，锁定输出直至复位。板级初始化或按键任务创建失败时，仍尝试启动网络和 HTTP，若为待验证 OTA 镜像则启动回滚流程。若日志出现 `Cannot confirm safe GPIO state`，请断电检查，不要接入灯板。

## 阶段 1 测试时的样板（R1、R2 均断开）

阶段 1 测量时 GPIO6 与 U7 的 EN 隔离，R1 也未上拉 EN。后续[空载升压试验](../power/README.md)已恢复 R2，R1 仍断开。下文原版接线中的 GPIO6 与 EN 同点测量只适用于 R2 导通的板子。

| 对 GND 测量的点 | 对应信号 | 本阶段预期 | 稳态实测 |
| --- | --- | --- | --- |
| R2 的 1 脚（U4 侧） | GPIO6，`+36V_EN_R` | 应用接管后接近 0 V。串口 `EN=0` 只反映这里。 | 未测电压 |
| U7 的 3 脚 | 升压 EN，`+36V_EN` | 接近 0 V | 0 V |
| R22 的 1 脚 | GPIO7，冷白 DIM | 接近 0 V，上电和复位时无有效高脉冲。 | 0 V |
| R21 的 1 脚 | GPIO10，暖白 DIM | 接近 0 V，上电和复位时无有效高脉冲。 | 0 V |

焊盘编号来自[生产网表](../../../../hardware/xuanhui-hub/production/xuanhui-hub-netlist-r1.0.ipc)。若通过割线断开，先断电确认测点与芯片引脚的通断。U7 的 EN 有典型 950 kΩ 内部下拉，见 [TPS55340 手册 §7.3.7](https://www.ti.com/lit/ds/symlink/tps55340.pdf#page=11)。即使升压停止，VBUS 仍可经 L4、D4 到达标为 `+36V` 的输出端，那里可能有接近输入的电压。阶段 1 若出现意外升压，立即断电检查。本次样板实际升压目标约为 33.18 V。

这块板可验证启动、双 DIM 和按键。实际 EN 的 MCU 控制、Q1 与 GPIO6 共线的行为、完整装配时带灯上电是否误闪，需在恢复对应接线后另测。

### 2026-12-11 实机记录

- 首轮按成品方向向 USB-C 拨动两次，均读到 GPIO2，按下至松开的日志间隔为 420、470 ms。原 PCB 网络名 `RightPush` 对应成品左键，`LeftPush` 对应成品右键。首轮中键持续按住 4.07 秒，仅记录一对事件。
- 修正方向后，OTA 从 `ota_0` 切到 `ota_1`，设备报告镜像有效，ELF SHA-256 前缀为 `08587a18e`。软件重启时串口在 227 ms 打印 `EN=0, warm=0, cool=0, PWM=2000 Hz`，随后重新连上 Wi-Fi。
- 修正版依次操作左、中、右、SW1，各收到一对按下、松开事件。对应 GPIO2、1、0、9，日志间隔依次为 470、420、450、180 ms。这些间隔是去抖后的按住时间。
- 用户反馈 R21、R22 信号端及 U7 第 3 脚对 GND 均为 0 V。当前样板的双路 DIM 和升压 EN 稳态低电平检查通过。
- GPIO6 仅有串口低电平回读，尚未单独测量电压。冷启动、复位及 USB 下载期间的瞬态波形和完整装配后的误闪仍待验证。

## 原版接线下应用接管前的硬件行为

从上电、复位释放、ROM 到 bootloader，应用尚未执行。停留在 ROM 下载模式时，整个等待期间都由硬件和 ROM 决定引脚状态。

- R21、R22 将 GPIO10 / 暖白 DIM 和 GPIO7 / 冷白 DIM 下拉，预期两路接近 0 V。GPIO6 通过 R2 接升压 EN，R1 上拉到 3.3 V，Q1 可受 CH224_PG 控制拉低。因此接管前 EN 可能为高，需单独记录持续时间。不能用 EN 推断 PG、VBUS 或 36 V 输出。
- 本次样板与[当前 PCB](../../../../hardware/xuanhui-hub/xuanhui-hub.kicad_pcb)均为 R4 装、R3 不装。历史 BOM/CPL 列出 R3，复测前请核对实装。GPIO5 / USB_SEL 由 R4 下拉，R5 拉低 U2 的 OE，USB 数据默认接 GPIO18/19。应用不重配这三个引脚。
- GPIO2、8、9 参与启动绑带采样。下载测试时仅按住 SW1，避免同时按住 SW2 左键（GPIO2，朝 USB-C）。乐鑫列出 GPIO6、7、10 上电时可能有短暂低电平毛刺，实际波形以板测为准。参见 [ESP32-C3 启动绑带与 GPIO 指南](https://docs.espressif.com/projects/esp-hardware-design-guidelines/en/latest/esp32c3/schematic-checklist.html)。

## 示波器与串口检查

1. 先断电并断开灯板。使用高阻 10× 探头和短地线，所有地夹接板上 GND。CH1 接 GPIO6，CH2 接 GPIO7 / C_PWM，CH3 接 GPIO10 / W_PWM，CH4 接 3V3 或 MCU 的 CHIP_EN 作为触发参考。R2 断开时，再将 CH1 改接 U7 的 EN 重测。区分 MCU 复位脚和升压 EN。
2. 插线前开启单次采集，保留预触发。先用长记录覆盖上电到联网，再分别对两个 DIM 做上升沿或正脉宽触发，放大检查短脉冲。复位时改用 CHIP_EN 边沿触发。串口可用 `idf.py -p /dev/cu.usbmodemXXXX monitor --no-reset`，端口替换为实机端口。
3. 逐项执行下表。应用完成板级初始化时应由 `xh_board` 打印 `EN=0, warm=0, cool=0, PWM=2000 Hz`。该行是完成标记，USB 枚举可能使早期日志缺失。接管后三路均应保持接近 0 V。零占空比时示波器看不到 2 kHz 方波，日志中的频率来自定时器配置检查。

| 场景 | 操作和预期 |
| --- | --- |
| 冷启动 | 充分断电后接入电源，记录 EN 是否曾被上拉。双 DIM 全程应无有效高脉冲。 |
| 复位 | 保持供电，分别触发 MCU 硬复位和软件重启。检查复位前后及 LEDC 接管瞬间，DIM 不应抬高。 |
| USB 启动与调试 | 用数据线接电脑，正常启动并连接 USB Serial/JTAG，检查枚举、日志和调试连接。打开、关闭串口时不应点亮。 |
| 按住 SW1 上电 | 验证进入下载模式，保持数秒观察 DIM，期间不应有应用日志。松开 SW1，完全断电后再正常上电检查。 |
| 启动时已按下 | 分别按住 SW2 右键、中键上电。稳定松开前无按键事件，首次松开也不报事件。再按一次才有一对日志。SW1 和左键可在绑带采样结束后、应用开始前按下测试。 |
| 正常运行 | 依次短按并松开 SW2 左（朝 USB-C）、中、右（远离 USB-C）和 SW1。每键应各出现一次 `pressed` 和 `released`，对应 GPIO2、1、0、9。按住不重复，联网或浏览管理页时三路输出保持低。 |

4. 每轮保存供电方式、复位原因、三路波形、EN 高电平持续时间、两个 DIM 峰值与脉宽、串口日志。若发现可疑高脉冲，保持灯板断开，按发生在接管前或接管后定位。确认波形安全后再断电接回灯板，复测并观察是否误闪。没有实测记录时，不能判定硬件无误点亮。
