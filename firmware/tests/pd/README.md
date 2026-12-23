# CH224Q PD 协商测试

验证 `main/pd-policy.c` 与 `main/ch224q.c` 的能力帧解析、CRC-32 校验、3 A / ≥30 W 选档策略、证据等级判定及 I²C 总线异常恢复。电气约束见[硬件指南](../../../docs/hardware-guide.md#usb-pd-与-3-a-输入约束)。

## 主机回归

在 `firmware/` 目录执行：

```sh
sh tests/pd/run.sh
```

直接编译生产代码，覆盖 20 V/5 A 与 15 V/3 A 冲突淘汰、30 W 等效选高压、12 V/2 A 与 9 V/3 A 降额、无 PD / 畸形帧 / CRC 错误拒绝、同电流多档 `ambiguous` 下界，以及 I²C 超时退避与拔插重协商。

## 实机只读采样

在已绑定 OTA 的局域网 Mac 上读取 `GET /api/pd` 快照（例如每秒读 1 次，共 3 次）：

```sh
python3 -B tests/pd/read.py 3
```

需要核对 R6 上电首包及每次重协商的实际 RDO 请求电流是否 ≤3 A 时，应配合被动 USB PD 分析仪从插线前开始抓包核查。
