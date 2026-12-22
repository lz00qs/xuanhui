# 玄晖 · XuanHui

玄晖是一套支持冷暖调光的灯具。ESP32-C3 控制板负责 USB PD 协商、功率管理和本地按键控制。8 串 SW2 样板支持离线网页、HomeKit 和局域网 OTA。

## 工程入口

| 模块 | 工程与说明 |
| --- | --- |
| Hub 控制板 | [KiCad 工程](hardware/xuanhui-hub/xuanhui-hub.kicad_pro) · [原理图](hardware/xuanhui-hub/xuanhui-hub.kicad_sch) · [PCB](hardware/xuanhui-hub/xuanhui-hub.kicad_pcb) |
| Bar 灯条 | [KiCad 工程](hardware/xuanhui-bar/xuanhui-bar.kicad_pro) · [原理图](hardware/xuanhui-bar/xuanhui-bar.kicad_sch) · [PCB](hardware/xuanhui-bar/xuanhui-bar.kicad_pcb) |
| 插头与拼板 | [Plug 工程](hardware/xuanhui-plug/xuanhui-plug.kicad_pro) · [拼板工程](hardware/xuanhui-panelization/xuanhui-panelization.kicad_pro) |
| 机械结构 | [总装与零件](mechanical/README.md) · [桥架](mechanical/xuanhui-bridge-170/README.md) · [控制板外壳](mechanical/xuanhui-hub-enclosure/README.md) |
| 固件 | [开发构建](software/xuanhui-hub/README.md#开发构建) · [USB 烧录](software/xuanhui-hub/README.md#首次烧录与旧设备迁移) · [配网](software/xuanhui-hub/README.md#首次配网) · [验收](software/xuanhui-hub/README.md#主机与实机验收) |

## 使用设备

首次上电连接 `XuanHui-XXXX`，打开 [192.168.4.1](http://192.168.4.1) 配网。连接同一局域网后访问 [玄晖控制台](http://xuanhui-hub.local)。多机版使用 `xuanhui-hub-xxxx.local`。点灯前请按[样板说明](software/xuanhui-hub/tests/sw2/sample.md)填写实测输入功率。

网页右上角切换中文与 English。若要更改 HomeKit 配件名，登录后进入「设备管理 → 智能家居 → 配件名称」，选择「玄晖」或「XuanHui」。详见 [HomeKit 配对和发现检查](software/xuanhui-hub/tests/homekit/README.md)。

## 制作前核对

- 当前 Hub PCB 装配为 R4 焊接、R3 不装，历史 BOM/CPL 记录为 R3。Bar 工程为 2.0，仓内历史生产包为 1.0。请按实际板卡版本和装配选项重新导出，复核 Plug 与拼板的 DRC 和未连接项。
- 历史 STEP、STL、3MF 和生产压缩包保留原始内容。重导前核对 CAD 装配引用、打印预设、工程名与版本。Fabrication Toolkit 导出后可使用[生产文件命名脚本](hardware/normalize-exports.py)整理配套文件。
