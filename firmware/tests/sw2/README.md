# SW2 本地控制与样板曲线测试

验证 `main/sw2.c` 按键状态机，以及 8 串 SW2 样板专用的 `main/sw2-sample.c` 与 `main/pdm-ledc.c`（亮度曲线、5 µs 最小脉宽、16 周期低亮 PDM 与供电准入）。操作说明见[使用指南](../../../docs/user-guide.md#3-实体按键操作)。

## 主机回归

在 `firmware/` 目录执行：

```sh
sh tests/sw2/run.sh
sh tests/sw2/run-sample.sh
SANITIZE=1 sh tests/sw2/run.sh
SANITIZE=1 sh tests/sw2/run-sample.sh
```

- `run.sh`：模拟时钟覆盖 599/600 ms 长短按边界、30 ms 去抖、长按交替调色、触边不折返、侧键 5% 轻拨与 400 ms / 80 ms 连续步进、多键冲突与外部关灯取消。
- `run-sample.sh`：遍历 100 档亮度 × 2301 个整数色温，验证低亮 16 周期 PDM 密度分配、跨周期交错检查、DIM 异常高电平抽查故障关断、PD 切档暂停与恢复，以及自定义亮度上下限约束。
