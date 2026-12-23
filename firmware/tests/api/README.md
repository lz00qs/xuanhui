# 灯光 HTTP API 测试

验证灯光与状态接口的解析校验、会话鉴权、并发合并与错误码约束。接口规范见 [HTTP API 参考](../../../docs/http-api.md)。

## 主机回归

在 `firmware/` 目录执行（依赖已完成构建生成的 `managed_components/espressif__cjson`）：

```sh
sh tests/api/run.sh
SANITIZE=1 sh tests/api/run.sh
```

覆盖 JSON 严格校验（长度、类型、范围、重复/未知键）、会话过期与替换、部分更新合并、限亮比例反映，以及 SW2 样板网页开灯与开关互斥逻辑。

## 实机验收（仅限单次带载版）

仅在已绑定 OTA（`./ota.py --setup <IP>`）且运行 `build-load` 固件的 8 串样板上执行，测试前确认带载试验处于空闲状态：

```sh
python3 -B tests/api/verify.py read
python3 -B tests/api/verify.py contract
python3 -B tests/api/verify.py reconnect
```

- `read`：核对设备身份、mDNS 解析、登录、空闲禁灯与注销失效。
- `contract`：验证 401/403/400/413、部分更新、幂等和连续写入，结束后自动还原原目标。
- `reconnect`：尝试不存在的 Wi-Fi 验证换网失败自动回退（会短暂断网，依赖 DHCP 续租原 IP）。
