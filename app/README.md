# 玄晖控制台

用手机或电脑控制灯具、设置 Wi-Fi 和更新固件。只想用浏览器控灯，可以直接看[使用指南](../docs/user-guide.md)。

## 安装

控制台 **0.1.0** 随 [玄晖 v2.0.0](https://github.com/lz00qs/xuanhui/releases/tag/v2.0.0) 发布。请选择自己的系统下载。

| 平台和下载 | 安装与启动 |
| --- | --- |
| [Android 12 及以上 · APK](https://github.com/lz00qs/xuanhui/releases/download/v2.0.0/xuanhui-android-v0.1.0-build1.apk) | 安装后打开「玄晖控制台」，扫描蓝牙时允许「附近设备」 |
| [macOS 12 及以上 · ZIP](https://github.com/lz00qs/xuanhui/releases/download/v2.0.0/xuanhui-macos-v0.1.0-build1.zip) | 解压后把 XuanHui 拖入「应用程序」。打开后看菜单栏。支持 Apple 芯片和 Intel，应用已通过 Apple 公证 |
| [Windows x64 · ZIP](https://github.com/lz00qs/xuanhui/releases/download/v2.0.0/xuanhui-windows-x64-v0.1.0-build1.zip) | 完整解压，保留 DLL 和 data 文件夹。双击 `xuanhui_app.exe`，从任务栏托盘打开。此包未签名 |
| iOS 15 及以上 | 暂需用 Xcode [自行构建](#运行)。使用时按连接方式允许「蓝牙」或「本地网络」 |

Windows 启动时若提示缺少 `VCRUNTIME140` 或 `MSVCP140`，请安装微软的 [Visual C++ v14 运行库（x64）](https://learn.microsoft.com/zh-cn/cpp/windows/latest-supported-vc-redist?view=msvc-170)。

**从开发版迁移**　Android 和 macOS 应用标识为 `top.hylcreative.xuanhui`。旧标识下的设置、灯具和密码不会自动迁移。若 Android 提示签名冲突，先确认已记下灯具地址和管理密码，再卸载旧测试包。重新添加灯具即可，无需重置灯具。

## 连接灯具

手机打开「设备」，电脑打开「设备管理 → 添加灯具」。选一种方式连接即可。

- **局域网（LAN）**　连接灯具所在的网络，选择发现的灯具，或输入它的 IP 或 `xuanhui-hub-xxxx.local` 地址，用灯具管理密码登录。
- **蓝牙（BLE）**　使用 v2 固件。上电等 3 秒，按住 SW1 3–5 秒后松开，在 App 扫描并选择灯具。确认请求来自本机后按拨轮中键同意。[完整配对步骤](../docs/user-guide.md#蓝牙控灯)

新灯需要[先设置功率](../docs/user-guide.md#2-首次点灯与功率配置)。已经配对的设备可离线控灯，修改设置前在「设备概览」登录。

| 操作 | 手机 | 电脑 |
| --- | --- | --- |
| 开灯、调亮度或色温 | 「灯光」页，点灯名切换灯具 | 点菜单栏或托盘图标，打开快捷面板 |
| 添加、切换或管理灯具 | 「设备」页 | 右键图标，打开「设备管理」 |
| 改名、配网、配置功率或接入智能家居 | 「设备」中选灯后点对应项目 | 选灯后进入「设备设置」 |
| 固定使用蓝牙或局域网 | 右上角齿轮 → 本机设置 | 设备管理 → 本机设置 |

关灯时调光控件会停用。开灯后再拖动滑块。已添加两种连接时，自动模式优先用局域网，离线时尝试同一盏灯的蓝牙。[添加另一种连接](../docs/user-guide.md#蓝牙设备管理与连接开关)

### 断开、退出和移除有什么区别

- **断开蓝牙**会暂停自动重连，仍保留配对。点「重新连接」或「恢复蓝牙重连」恢复。系统结束 App 进程后，需重新打开才能重连。
- **退出登录**会暂停这盏灯在两种连接上的管理员自动登录。已配对蓝牙仍可控灯。要删除本机保存的密码，选「忘记已保存密码」。
- **移除连接**只删除本机记录。移除最后一种连接时也会删除保存的密码。要让灯具不再接受某台设备，须[解除蓝牙配对](../docs/user-guide.md#解除蓝牙配对)。

登录时默认勾选「记住此设备密码」，同一盏灯的两种连接共用。Apple 平台使用钥匙串，Windows 使用凭据管理器，Android 使用 Keystore 中的密钥加密本机凭据。取消勾选后，密码仅在本次运行期间保留。

## 固件更新

手机打开「升级」，电脑打开「设备设置 → 固件更新」。v2 发布固件使用同一份 `.xhota`，确认安装前核对目标灯具和连接方式。升级时保持供电，App 留在前台。[升级步骤](../docs/user-guide.md#固件更新) · [旧版迁移](../firmware/README.md#从制作包固件升级)

## 运行

进入本目录，使用 Flutter 3.44 或以上版本及 Dart 3.13 或以上版本。

- **Android 12（API 31）及以上**　需要 Android SDK 和 JDK 17。实机调试时开启 USB 调试并在手机上授权电脑。
- **iOS 15 及以上**　在 Mac 上用 Xcode 打开 `ios/Runner.xcworkspace`。实机运行前，创建本机文件 `ios/Flutter/Signing.xcconfig`，写入 `DEVELOPMENT_TEAM = YOUR_TEAM_ID` 并替换为自己的团队 ID。请确保开发签名与 Bundle ID 匹配。模拟器无需签名。
- **桌面**　macOS 需要 Xcode，Windows 需要 Visual Studio 的「使用 C++ 的桌面开发」工作负载。

```sh
flutter pub get
flutter devices
flutter run -d macos  # Windows 改为 windows，手机改为上一步列出的设备 ID
```

Android 本地调试包可用 `flutter build apk --debug` 生成。当前 Android 工程的 release 构建也使用调试签名，分发前需另配应用签名密钥。

在「本机设置 → 调试」可开启模拟设备，试用界面。用真实 ESP32-C3 裸板调试蓝牙、Wi-Fi 或升级时，请用 [App 测试板](../firmware/README.md#ch340-app-测试板)。测试固件与整灯固件不能混用。

### macOS 本地签名（可选）

工程默认使用临时签名，重新编译后 macOS 可能再次询问是否允许访问钥匙串。要让多次构建沿用同一签名身份，请先在 Xcode 配置 Apple Development 证书，再创建 `macos/Runner/Configs/Signing.xcconfig`，将 `YOUR_TEAM_ID` 替换为自己的 Apple 开发者团队 ID。

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
CODE_SIGN_IDENTITY = Apple Development
```

Git 会忽略该文件。配置后，照常运行 `flutter run -d macos` 或 `flutter build macos` 即可，Debug、Profile 和 Release 均使用本机开发签名。在 Mac App Store 之外公开分发时，另用 Developer ID Application 签名并[提交 Apple 公证](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。

### 应用内验签

发布版安装包会用[发布公钥](../firmware/xuanhui-ota-public.pem)预先验签。自行构建时，应用默认检查包头、镜像完整性、项目和版本，设备始终使用内置的 Ed25519 公钥验证签名。若希望应用在传输前也验签，编译时传入同一公钥的 **32 字节原始值经 Base64 编码**。固件构建参数使用 PEM 文件路径，Flutter 参数使用编码后的字符串。以下命令从仓库根目录运行，使用已激活的 ESP-IDF Python 和本地开发公钥。自定义公钥时相应替换路径。

```sh
KEY="$(cd firmware && python -B - <<'PY'
from base64 import b64encode
from pathlib import Path
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
from ble_ota_sign import load_public
key = load_public(Path('.ble-ota-keys/public.pem'))
print(b64encode(key.public_bytes(Encoding.Raw, PublicFormat.Raw)).decode('ascii'))
PY
)"
cd app && test -n "$KEY" && flutter build apk --debug --dart-define="XH_BLE_OTA_PUBLIC_KEY=$KEY"
```

使用 `flutter run -d <设备 ID>` 调试时也可加同一个 `--dart-define` 参数。OTA 私钥只由签名方保管，勿放入应用或传给 Flutter。

## 自动检查

改动 `app/` 的分支推送和拉取请求会触发 [App CI](https://github.com/lz00qs/xuanhui/actions/workflows/app-ci.yml)。在本目录依次运行以下命令可复现检查，Flutter 版本见[工作流配置](../.github/actions/setup-flutter/action.yml)。

```sh
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test
flutter analyze --no-pub
flutter test --no-pub
```

### 手动构建

在 [Actions → Build](https://github.com/lz00qs/xuanhui/actions/workflows/build.yml) 选择分支和目标，完成后从 Artifacts 下载。手动构建的 APK 使用调试签名，DMG 内应用使用临时签名，Windows 包未签名。自动检查不会生成安装包。

[桌面设计导入插件](design/figma/xuanhui-desktop/manifest.json) · [局域网 HTTP API](../docs/http-api.md) · [蓝牙协议](../firmware/README.md#ble-控灯协议)
