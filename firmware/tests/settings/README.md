# 灯光记忆与恢复出厂测试

验证 `main/settings-policy.c` 与 `main/settings-store.c` 的 NVS 压缩记录、CRC 校验、延迟合并写入、SW1 8–13 秒恢复出厂窗口及与 OTA/换网的互斥。功能说明见[使用指南](../../../docs/user-guide.md#6-离线维护热点与恢复出厂)和[烧录、OTA 与故障恢复](../../../docs/ota-and-recovery.md)。

## 主机回归

在 `firmware/` 目录执行：

```sh
sh tests/settings/run.sh
SANITIZE=1 sh tests/settings/run.sh
```

覆盖 64 位偏好与功率/亮度范围编解码、单比特损坏回退、延迟写入合并、上电按住/早松/超时/抖动取消、OTA 期间按键屏蔽，以及 34 处 NVS 掉电中断恢复出厂的幂等重试。

## 实机核查

- **非破坏性闪灯演练**：使用单次带载版执行 [load/README.md](../load/README.md) 中的 `hints` 模式（锁定 `reset_inhibited=true`），可安全验证 SW1 第 5 秒单闪与第 8 秒双闪提示而不清除配置。
- **真实恢复出厂**：请先记录灯具功率并在原平台移除 HomeKit 配件，重启解除演练保护后按 SW1 8–13 秒松开，核对旧凭据失效并重新广播 `XuanHui-XXXX` 配网热点。
