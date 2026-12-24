# 玄晖桌面控制台

Flutter 客户端沿用 [Figma 桌面设计稿](https://www.figma.com/design/nzkECTQTH3OIPZijbMHmBt/aureveil-light-hub-web?node-id=83-2) 的深浅色 Token、桌面组件和流程。菜单栏或任务栏托盘提供开关、亮度、色温和灯具切换。设备管理窗口提供概览与供电详情、功率与亮度、网络与维护、智能家居和固件更新。

## 运行

进入本目录，用 Flutter 3.44 或更新版本运行对应的平台目标。macOS 需要 Xcode，Windows 需要 Visual Studio 的「使用 C++ 的桌面开发」工作负载。

```sh
flutter pub get
flutter run -d macos
```

Windows 使用 `flutter run -d windows`。右键菜单栏或托盘图标可打开设备管理、本机连接偏好或退出应用。

## 连接灯具

- 首次启动默认使用模拟设备，可体验多灯切换、控灯和管理流程。
- 试用实灯时，在「本机连接偏好」中关闭模拟设备并选择自动或仅 LAN。到设备管理添加灯具，使用 mDNS 发现，或输入灯具主机名（`xuanhui-hub-xxxx.local`）或 IP 地址。首次配网可在加入灯具热点后添加 `192.168.4.1`。
- 灯具记录和连接偏好保存在本机；登录时默认将设备管理密码与会话令牌保存到系统凭据库（macOS 钥匙串 / Windows 凭据管理器），应用重启、会话过期或灯具重启后可自动静默重登，也可在「本机连接偏好」或移除灯具时清除。取消勾选「记住此设备密码」时凭据仅保留在内存。固件支持多端并行会话与滑动续期。
- 实机管理、首次配网和 OTA 走现有 LAN HTTP API。实机 BLE 需要灯端支持 GATT 控灯。自动模式下当前实机使用 LAN。
- OTA 请选择玄晖 ESP32-C3 应用 `.bin`。更新结果会根据灯具重启后回读的镜像、版本和分区确认。从使用 `xuanhui-hub.local` 的旧固件升级时，先用局域网 IP 添加并选中灯具，以便在主机名变化后核验重启。

[使用指南](../docs/user-guide.md) · [局域网 HTTP API](../docs/http-api.md)
