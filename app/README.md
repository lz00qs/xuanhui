# 玄晖桌面控制台

玄晖控制台固定使用深色外观。菜单栏或任务栏托盘提供开关、亮度、色温和灯具切换。设备管理左侧用于选择和添加灯具，右上方的标签页用于查看或配置当前灯具。「本机设置」独立放在左下角，只修改当前电脑的连接偏好。macOS 管理窗口打开时，也可通过「XuanHui → 设置…」或 `⌘,` 打开本机设置。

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
- 灯具记录和连接偏好保存在本机；登录时默认将设备管理密码与会话令牌保存到系统凭据库（macOS 钥匙串 / Windows 凭据管理器）。应用重启、会话过期或灯具重启后可自动静默重登；在「设备概览 → 设备登录」可忘记已保存的密码，移除灯具也会清除该灯具的凭据。取消勾选「记住此设备密码」时凭据仅保留在内存。固件支持多端并行会话与滑动续期。
- 实机管理、首次配网和 OTA 走现有 LAN HTTP API。实机 BLE 需要灯端支持 GATT 控灯。自动模式下当前实机使用 LAN。
- OTA 请选择玄晖 ESP32-C3 应用 `.bin`。更新结果会根据灯具重启后回读的镜像、版本和分区确认。从使用 `xuanhui-hub.local` 的旧固件升级时，先用局域网 IP 添加并选中灯具，以便在主机名变化后核验重启。

## Figma 设计稿

[桌面深色迭代](https://www.figma.com/design/nzkECTQTH3OIPZijbMHmBt/aureveil-light-hub-web?node-id=136-425)已同步到原设计文件，包含快捷控灯的正常和离线状态、本机设置及设备概览四个可编辑画板。

若需重新导入，在 Figma 桌面端打开有编辑权限的[原设计文件](https://www.figma.com/design/nzkECTQTH3OIPZijbMHmBt/aureveil-light-hub-web?node-id=87-2)。从 **Plugins → Development → Import plugin from manifest…** 选择本地 [manifest.json](design/figma/xuanhui-desktop/manifest.json)，再运行「玄晖控制台 · 桌面设计导入」。插件无需网络，不会覆盖原稿或已导入的画板。

[使用指南](../docs/user-guide.md) · [局域网 HTTP API](../docs/http-api.md)
