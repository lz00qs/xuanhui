# 玄晖硬件工程

本目录包含玄晖灯具的 4 个 KiCad 硬件工程，覆盖主控驱动板、冷暖双色温灯条、端部转接插头板以及灯条拼板。完整的引脚定义、实装约束与供电安全说明见[硬件指南](../docs/hardware-guide.md)。

## 工程一览

| 模块 | 目录与入口 | 工程修订 | 说明 |
| --- | --- | --- | --- |
| Hub 主控板 | [xuanhui-hub.kicad_pro](xuanhui-hub/xuanhui-hub.kicad_pro) · [原理图](xuanhui-hub/xuanhui-hub.kicad_sch) · [PCB](xuanhui-hub/xuanhui-hub.kicad_pcb) | 1.0 | ESP32-C3-FH4 主控、CH224Q USB PD 受电、TPS55340 升压、双路 PT4115E 恒流调光、SW1/SW2 按键、环境光传感器 D2 |
| Bar 灯条板 | [xuanhui-bar.kicad_pro](xuanhui-bar/xuanhui-bar.kicad_pro) · [原理图](xuanhui-bar/xuanhui-bar.kicad_sch) · [PCB](xuanhui-bar/xuanhui-bar.kicad_pcb) | 2.0 | 冷暖双色温 LED 灯条（2700 K / 5000 K，单板每色 15 并），适配 2611 铝型材 |
| Plug 插头板 | [xuanhui-plug.kicad_pro](xuanhui-plug/xuanhui-plug.kicad_pro) · [原理图](xuanhui-plug/xuanhui-plug.kicad_sch) · [PCB](xuanhui-plug/xuanhui-plug.kicad_pcb) | 1.0 | 2611 型材端部接线转接板，含 [PCB STEP](xuanhui-plug/xuanhui-plug-pcb-r1.0.step) |
| Panelization 拼板 | [xuanhui-panelization.kicad_pro](xuanhui-panelization/xuanhui-panelization.kicad_pro) · [PCB](xuanhui-panelization/xuanhui-panelization.kicad_pcb) | 1.0 | 8 串灯条拼板工程与历史生产包 |

## 制板与贴片前核对

仓内 `production/`、`bom/` 与 `*.step` 为历史导出的参考快照，正式打样或 SMT 贴片前请按当前 KiCad 源文件重新核对并导出：

- **Hub 主控板**：当前实装为 **R4 焊接、R3 不装**（USB D± 默认直连 ESP32-C3），升压反馈分压实装为 **R19 = 260 kΩ、R20 = 10 kΩ**（标称约 33.18 V），适配 8 串灯板。历史 `r1.0` BOM/CPL 仍记录 R3 焊接与 R19 = 280 kΩ（约 35.64 V），复刻时请按实际灯串电压与调试路径调整。
- **Bar 灯条板**：当前 KiCad 源文件为 **2.0**（每色 15 并），而 `xuanhui-bar/production/` 内保留的是 **1.0**（每色 16 并）历史生产包。实物 8 串样板与 `xuanhui-panelization` 网表一致，请以 2.0 工程重新导出制板文件。
- **Plug 与拼板**：制板前请在 KiCad 中复查 DRC、丝印和未连接项。
- **3D STEP 导出**：[Hub PCB STEP](xuanhui-hub/xuanhui-hub-pcb-r1.0.step) 与 [Plug PCB STEP](xuanhui-plug/xuanhui-plug-pcb-r1.0.step) 供[机械装配](../mechanical/README.md)引用，重新导出时请保持原点、轴向与单位一致。

## 生产文件导出规范

各工程已配置 `fabrication-toolkit-options.json` 与 `ibom.config.ini`。使用 KiCad Fabrication Toolkit 导出 `xuanhui-<module>-gerber-r<rev>.zip` 后，可运行命名整理脚本统一 BOM、CPL、位号表与 IPC 网表文件名：

```sh
python3 scripts/normalize-kicad-exports.py hardware/xuanhui-hub/production/xuanhui-hub-gerber-r1.0.zip
```
