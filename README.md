# 玄晖 · XuanHui

玄晖是一盏可以自己做的开源桌灯。两段 40 cm 的灯条装在可调支架上，灯头横跨约 90 cm。用拨轮就能调亮度和色温，从 2700 K 暖光调到 5000 K 冷光。也可以通过蓝牙、手机浏览器或 Home Assistant 控制。

**[下载 v2.0.0 制作包](https://github.com/lz00qs/xuanhui/releases/download/v2.0.0/xuanhui-v2.0.0-diy-kit.zip)** · [下载控制台 App](app/README.md#安装) · [首次点灯](docs/user-guide.md) · [从 v1 升级](firmware/README.md#从制作包固件升级)

![玄晖点亮后的桌面实拍，右侧桌夹支架托住两段灯条](docs/images/lamp-installed.jpg)

## 动手前

- **制作难度**　需要焊接贴片元件、检查接线和测量功率。主控板有细小焊盘，可委托工厂贴片。桥架和控制盒可自行或委托 3D 打印。
- **预算**　按[采购清单](hardware/xuanhui-bom.xlsx)估算，首台元件、结构件、线束和一张钢网约 **104 元**。另计制板、贴片、打印、导热材料、电源、起订余量和运费。
- **供电**　默认整灯满亮实测约 **24 W**。准备支持 12、15 或 20 V 固定档的 USB-C PD 电源、USB-C 功率计和万用表。整机输入上限 **3 A**。5 V、9 V 只能配网和维护。

## 从零制作

[制作包](https://github.com/lz00qs/xuanhui/releases/tag/v2.0.0)含制板文件、采购清单、打印模型、固件和离线教程。解压后用浏览器打开 `START-HERE.html`，无需编译。

| 步骤 | 要做的事 |
| --- | --- |
| 1. [备料与打板](hardware/README.md) | 做 1 块主控板，备齐 8 块灯板和 3 块转接板。可同时[打印桥架和控制盒](mechanical/README.md) |
| 2. [焊接与接线](hardware/README.md#焊接与接线) | 核对灯珠极性、两条线的线序和末板回接。先别接主控板 |
| 3. [用浏览器烧录](firmware/README.md#首次-usb-烧录) | 单独连接主控板，选择 `*-factory.bin`，写入地址 `0x0` |
| 4. [装好灯头和支架](mechanical/lamp-400/README.md) | 看爆炸图装配，复查绝缘，最后连接控制盒 |
| 5. [配网与首次点灯](docs/user-guide.md) | 设置管理密码，测待机功率，低亮试灯，再测满亮功率 |

> **操作前先断电。** 关灯后灯板接口仍可能带电。焊接、插拔灯板或移动表笔前，断开所有电源，用万用表确认主控板上 C34 的正端对地接近 0 V。[查看安全说明](docs/hardware-guide.md#板级调试安全须知)

## 已经装好了

**首次配网**　上电等 3 秒，按住控制盒上的 SW1 约 4 秒后松开。连接 `XuanHui-XXXX`，打开 [192.168.4.1](http://192.168.4.1)，或直接[配对蓝牙](docs/user-guide.md#蓝牙控灯)。新灯需要先[设置功率](docs/user-guide.md#2-首次点灯与功率配置)才能正常点亮。

**已在用 v1.0.0 制作包**　旧固件 `8s-1.17` 首次上电自动开热点。想用蓝牙和签名升级，请看[迁移步骤](firmware/README.md#从制作包固件升级)。

[拨轮怎么用](docs/user-guide.md#3-实体按键操作) · [灯不亮怎么办](docs/user-guide.md#供电与输出故障) · [更换 Wi-Fi](docs/user-guide.md#6-离线维护热点与恢复出厂) · [接入 Home Assistant](docs/user-guide.md#接入-home-assistant)

## 修改设计或开发

[电路与引脚](docs/hardware-guide.md) · [机械模型](mechanical/README.md) · [固件编译](firmware/README.md#开发构建) · [控制台 App](app/README.md) · [HTTP API](docs/http-api.md) · [固件测试](firmware/tests/README.md) · [手动构建](app/README.md#手动构建)

感谢 [AXinsLab/desktop_smart_lamp](https://github.com/AXinsLab/desktop_smart_lamp) 提供设计参考。项目采用 [BSD-3-Clause](LICENSE) 许可，第三方组件见[固件许可说明](firmware/homekit/third-party.md)及 App 的 [Noto Sans SC](app/assets/fonts/NotoSansSC-OFL.txt) 和 [JetBrains Mono](app/assets/fonts/JetBrainsMono-OFL.txt) 字体许可。
