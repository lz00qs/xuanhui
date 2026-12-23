# OTA 打包与联调测试

验证应用镜像格式、版本包导出、`POST /api/ota` 契约、上传中断恢复与自检回滚。完整 OTA 机制见[烧录、OTA 与故障恢复](../../../docs/ota-and-recovery.md)。

## 主机镜像校验

在 `firmware/` 目录执行（传入一个或多个已构建的 `build-*/xuanhui-hub.bin`）：

```sh
python3 -B tests/ota/test-image.py build/xuanhui-hub.bin build-load/xuanhui-hub.bin build-sw2/xuanhui-hub.bin
```

校验原始镜像、同目录 `project_description.json` 与 `ota/xuanhui-hub-v*.bin` 一致性，并模拟测试错误工程、错芯片、非法版本、截断与校验失败。

## 实机联调（需要已绑定 OTA 的 SW2 样板）

```sh
image=build-sw2/ota/xuanhui-hub-vsw2-8s-1.17.bin
python3 -B tests/ota/verify.py contract "$image"
```

支持的子命令：

- `contract <bin>`：关灯状态下验证 401/403、错误芯片/工程/版本/超限/损坏镜像，以及上传中断后保持原分区与状态。
- `lit-interrupt <bin>`：带灯看护下中断上传，验证渐灭与原灯态恢复。
- `no-lamp <bin>`：断开灯板后验证完整写入、重启核验与 EN/PWM 保持为零。
- `rollback <failing-bin>`：使用专用的启动自检失败镜像验证自动回滚至原分区（普通构建不会生成该镜像）。
