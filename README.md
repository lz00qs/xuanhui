# 玄晖 · XuanHui

玄晖是一套开源冷暖双色温（2700 K–5000 K）桌面照明灯具工程，包含 KiCad 硬件电路、SOLIDWORKS 机械结构与 3D 打印件，以及基于 ESP32-C3 / ESP-IDF 的嵌入式固件。

整机采用双 400 mm 2611 铝型材搭配 170° 桥架与 8 块 Bar 2.0 灯板（冷暖各 120 颗 2835 灯珠），默认实测满亮功率约 **24 W**；可通过调整驱动采样电阻（PT4115E `Rcs`）提升至 **36 W**（实机散热已验证）。

## 主要特性

- **USB-C PD 供电与动态限亮**：CH224Q 协商 5 / 9 / 12 / 15 / 20 V 固定档位，严格遵循整机 3 A 输入上限，根据可用功率预算自动同比限亮。
- **高分辨率无频闪调光**：2 kHz 13-bit 错相 PWM + 16 周期低亮 PDM，Gamma 2.2 感知亮度曲线与倒色温混光。
- **多端协同控制**：实体拨轮按键、内置离线中英文 Web 控制台、HomeKit（支持 Apple 家庭与 Home Assistant），状态实时同步。
- **双分区安全 OTA 与故障恢复**：支持浏览器上传升级、启动自检自动回滚、离线维护热点与 SW1 按键恢复出厂。

## 目录结构

| 目录 | 说明 |
| --- | --- |
| [hardware/](hardware/README.md) | 4 个 KiCad 工程（Hub 主控板、Bar 灯条、Plug 转接板、拼板）、生产文件与整机采购 BOM |
| [mechanical/](mechanical/README.md) | 双 400 mm 整灯 SOLIDWORKS 总装、170° 桥架、Hub 控制板外壳、NB-35 支架参考模型及 STEP / 3MF / STL |
| [firmware/](firmware/README.md) | ESP32-C3 固件源码、离线 Web 控制台、HomeKit 适配补丁、OTA 工具及测试套件 |
| [docs/](docs/assembly.md) | 装配接线、硬件电气规格、使用与功率配置指南、烧录/OTA 与 HTTP API 参考 |
| [scripts/](scripts/export-production.py) | KiCad 生产文件导出与一致性校验脚本 |

## 文档导航

- **备料与硬件**：[整机与单板采购 BOM（Excel）](hardware/xuanhui-bom.xlsx) · [生产文件与打板说明](hardware/README.md) · [硬件架构与电气规格](docs/hardware-guide.md)
- **装配与结构**：[灯珠选购与整机装配接线](docs/assembly.md) · [机械结构与打印总览](mechanical/README.md) · [双 400 mm 整灯](mechanical/lamp-400/README.md) · [170° 桥架](mechanical/bridge-170/README.md) · [控制板外壳](mechanical/hub-enclosure/README.md)
- **固件与烧录**：[固件开发与构建](firmware/README.md) · [烧录、OTA 与故障恢复](docs/ota-and-recovery.md) · [测试套件说明](firmware/tests/README.md)
- **使用与接口**：[使用与首次点灯指南](docs/user-guide.md) · [HTTP API 参考](docs/http-api.md)

## 快速上手

1. **备料与装配**：按 [xuanhui-bom.xlsx](hardware/xuanhui-bom.xlsx) 采购板卡元件、结构件与成品线束；按 [hardware/README.md](hardware/README.md) 核对 Hub 关键实装件（R1/R3 不装，R2/R4 装，R19 为 261 kΩ），并按[装配与接线指南](docs/assembly.md)完成灯串与整灯组装。
2. **编译与烧录**：先断开灯板，在 `firmware/` 目录启用 `-DXH_8S_SAMPLE=ON` 编译，按[烧录、OTA 与故障恢复](docs/ota-and-recovery.md)完成首次 USB 完整烧录。
3. **首次配网**：连接设备热点 `XuanHui-XXXX`，浏览器访问 `http://192.168.4.1` 配置 2.4 GHz Wi-Fi 与管理密码；入网后访问 `http://xuanhui-hub.local`（多机版为 `http://xuanhui-hub-xxxx.local`）。
4. **首次点灯**：新装设备未配置功率前默认禁灯，按[使用指南](docs/user-guide.md#2-首次点灯与功率配置)在「设备管理 → 功率与亮度」填入实测功率即可正常点亮与调光。

## 安全提示

- USB-C 整机输入上限为 **3 A**，切勿接入超规格负载或绕过固件功率保护。
- 即使升压电路关闭，VBUS 仍可通过 `L4 → D4 → C34` 到达母线端子；接拔灯板、焊接或移动测试探头前请完全断电，并确认 C34 放电至接近 0 V（详见[板级调试安全须知](docs/hardware-guide.md#板级调试安全须知)）。
