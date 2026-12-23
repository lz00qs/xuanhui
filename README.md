# 玄晖 · XuanHui

玄晖是一套冷暖双色温（2700 K–5000 K）桌面照明灯具开源工程，包含 KiCad 硬件电路、SOLIDWORKS 机械结构与 3D 打印外壳，以及基于 ESP32-C3 / ESP-IDF 的嵌入式固件。

控制板负责 USB-C PD 固定档协商（整机 3 A 约束）、动态功率预算限亮、2 kHz 13-bit 错相调光与低亮 PDM、实体拨轮按键控制、内置离线中英文 Web 控制台、HomeKit 接入与双分区安全 OTA。

## 目录结构

| 目录 | 说明 |
| --- | --- |
| [hardware/](hardware/README.md) | 4 个 KiCad 工程：Hub 主控板、Bar 双色温灯条、Plug 转接插头板、Panelization 拼板及生产文件 |
| [mechanical/](mechanical/README.md) | SOLIDWORKS 整机总装、2611 铝型材 170° 桥架、两套 Hub 控制板外壳及 STEP / 3MF / STL 导出文件 |
| [firmware/](firmware/README.md) | ESP32-C3 固件源码、内置离线网页、HomeKit 适配补丁、OTA 工具及主机/实机测试套件 |
| [docs/](docs/user-guide.md) | 面向复刻者与开发者的正式文档：硬件指南、使用手册、HTTP API 参考与烧录/OTA 恢复 |
| [scripts/](scripts/normalize-kicad-exports.py) | 仓库级辅助工具（如 KiCad 生产文件命名整理脚本） |

## 文档导航

- **了解电路与接线**：[硬件总览](hardware/README.md) · [硬件指南与电气规格](docs/hardware-guide.md)
- **打印与组装结构**：[机械装配总览](mechanical/README.md) · [170° 桥架](mechanical/bridge-170/README.md) · [控制板外壳](mechanical/hub-enclosure/README.md)
- **编译、烧录与升级**：[固件开发与测试](firmware/README.md) · [烧录、OTA 与故障恢复](docs/ota-and-recovery.md)
- **配网、灯控与接口**：[使用指南](docs/user-guide.md) · [HTTP API 参考](docs/http-api.md)

## 快速上手

1. **硬件与结构复刻**：打样前请先核对 [hardware/README.md](hardware/README.md) 中的实装差异（Hub 当前为 R4 焊 / R3 不装、R19 = 260 kΩ 约 33.18 V；Bar 工程为 2.0）及 [mechanical/README.md](mechanical/README.md) 的打印与紧固件要求。
2. **编译与首次烧录**：按 [firmware/README.md](firmware/README.md) 构建固件（8 串 SW2 样板启用 `-DXH_SW2_SAMPLE=ON`），并通过 USB 完整烧录（见 [烧录与 OTA 指南](docs/ota-and-recovery.md)）。
3. **配网与点灯**：首次上电连接热点 `XuanHui-XXXX` 访问 [http://192.168.4.1](http://192.168.4.1) 完成配网；入网后打开 [http://xuanhui-hub.local](http://xuanhui-hub.local)（多机版 `xuanhui-hub-xxxx.local`），在「设备管理 → 功率与亮度」填写实测满亮/待机功率即可正常控灯与配对 HomeKit。

## 安全提示

- USB-C 整机输入上限为 **3 A**，切勿使用超出规格的灯串或绕过固件功率保护。
- 即使升压关闭，VBUS 仍可通过 `L4 → D4 → C34` 到达母线端子；接拔灯板或改动电路前请完全断电并确认 C34 放电至接近 0 V。详见[硬件指南](docs/hardware-guide.md#板级调试安全须知)。
