# 动态功率预算与限载测试

验证 `main/power-policy.c`、`main/power-control.c` 与 `main/power-selftest.c` 的预算计算、同比限亮、错相防重叠与降档保护。

## 主机回归

在 `firmware/` 目录执行：

```sh
sh tests/power/run.sh
SANITIZE=1 sh tests/power/run.sh
```

覆盖 10 万组浮点参考对照、0 预算与未标定禁灯、同电流多档保守下界、掉档即时压低与滞回平滑恢复、跨周期锁存检查、EN 丢失重试与板级错误锁定。

## 实机只读核对（普通保护版）

保持 J2 未接灯板，部署普通保护版后连续读取 12 次快照，核对自检通过、`state=idle`、EN 低且双路 PWM 与预算均为零：

```sh
./ota.py --check
./ota.py
python3 -B tests/power/verify.py 12
```

普通版默认未填入五档实测标定（`verified=false`）。如需开放普通版带载，请在受控台架上用被动 PD 分析仪、输入功率计与示波器实测各档参数后，逐档填入 [main/power.c](../../main/power.c) 的 `config`。
