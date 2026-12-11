# Aureveil Light Hub

ESP32-C3-FH4（4 MB）本地管理页支持 2.4 GHz Wi-Fi 配网、管理密码登录和应用固件 OTA。页面、样式及图标随固件提供，手机直连设备热点时也可使用。

## 从启动测试固件迁移

首次用 USB 写入 bootloader、双 OTA 分区表、OTA 数据与应用。此前只打印 `hellow world` 的固件使用单应用分区，需要完成这一步才能在网页中更新。

在本目录执行，端口替换为 Hub 实际的 `/dev/cu.usbmodem…`：

```sh
source "$HOME/.espressif/tools/activate_idf_v6.1.sh"
idf.py build
idf.py -p /dev/cu.usbmodemXXXX flash
idf.py -p /dev/cu.usbmodemXXXX monitor --no-reset
```

如果从旧工作副本编译且已有本地 `sdkconfig`，在 menuconfig 中选择 **Two large size OTA partitions** 并启用 **Bootloader app rollback support**。编译输出应包含 `ota_data_initial.bin` 和两个各 1700 KiB 的应用槽。实装 R4、未焊 R3 时，USB-C 直连 ESP32-C3。通常 esptool 能自动进入下载模式；如需手动进入，按住 SW1 给板子上电。手动烧录后松开 SW1，完全断电再上电。

## 首次配网

1. 未配网的 Hub 上电后会广播 `Aureveil-Hub-XXXX`。用手机直接加入，无需密码或串口。如果手机提示此网络无法上网，请选择保持连接。
2. 在浏览器打开 [配网页](http://192.168.4.1)。选择 2.4 GHz Wi-Fi（也可手动输入隐藏 SSID），填写该网络的密码并设置设备管理密码。首次配网使用开放热点和 HTTP，请在可信环境中操作。
3. Hub 连到路由器、获得 IP 并保存配置后会自动关闭热点。手机切回刚配置的 Wi-Fi，打开 [设备管理页](http://aureveil-hub.local) 并用管理密码登录。如果手机无法解析这个地址，可使用配网成功页显示的 IP，也可在路由器的设备列表中查找。
4. 首次配网失败时，热点会保持开放，方便更正设置。已配网的 Hub 在重启或路由器掉线后只重试已保存的 Wi-Fi。要更换网络，请在原网络仍可用时登录管理页修改。修改 Wi-Fi 和上传 OTA 固件均需管理密码登录。

## 后续无线调试

在本目录运行 `idf.py build`，然后在「固件与设备状态」选择 **build/aureveil-light-hub.bin**，点击「安装并重启」。保持供电和网络连接。网页显示上传进度，设备校验镜像后切换备用分区，网页在重启后核对实际运行的固件和分区。同一版本号的调试构建也可以更新。

网页只接受本项目的 ESP32-C3 应用镜像，最大 1700 KiB。上传中断、内容校验失败时不会激活新分区。新固件启动并初始化网络与 HTTP 服务后确认版本，确认前重启可触发 bootloader 回滚。管理密码和 Wi-Fi 参数保存在独立的 NVS 分区。重启后再次操作需要重新登录。后续若变更 bootloader 或分区布局，需要再使用 USB 完整烧录。
