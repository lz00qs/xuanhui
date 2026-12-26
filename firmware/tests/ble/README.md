# macOS BLE 控灯工具

[`xh_ble.py`](xh_ble.py) 用于正式固件。默认只读。指定控制参数会修改真实灯具的目标值，亮度和色温沿用固件的偏好保存规则。以下示例使用已绑定的 Mac。首次使用时，先在这台 Mac 上通过 [App 完成按键配对](../../../docs/user-guide.md#蓝牙控灯)，断开 App 的蓝牙连接，保留系统绑定。

同时验证两台客户端时，另一端可使用 [Android USB 测试探针](android/README.md)。

在 `firmware/` 目录使用 Python 3.11+ 和 `bleak==3.0.2`。首次使用时允许终端访问蓝牙。以下示例使用已装 Bleak 的 ESP-IDF Python。

```sh
PY="$HOME/.espressif/tools/python/v6.1/venv/bin/python"
"$PY" -B tests/ble/xh_ble.py scan
UUID='替换为 scan 列出的目标设备 UUID'
"$PY" -B tests/ble/xh_ble.py check --address "$UUID"
"$PY" -B tests/ble/xh_ble.py check --address "$UUID" --hold 60
"$PY" -B tests/ble/xh_ble.py check --address "$UUID" --brightness 37 --cct-k 3500
```

- `scan` 只列出正在广播正式控灯服务的设备。请核对目标板，使用这台 Mac 的 CoreBluetooth UUID。工具会校验服务、特征及协议标识，再读取受保护状态。已绑定设备可直接恢复加密连接。写入超时后不会自动重发。
- `--hold` 保持订阅并打印收到的状态。在这段时间从另一台已配对的设备或网页改变目标，核对开关、亮度、色温和版本号。通知中没有写入方标识。静默等待结束只能说明保持了连接。
- 写入参数可任意组合。用 `--on 0` 关灯，开灯需明确指定 `--on 1` 并满足固件的供电和功率条件。亮度为 1–100 整数，仍受已配置上下限约束。色温为 2700–5000 整数 K。省略的字段保持原值。
- 单次写入核对 ATT 应答、变更通知和取消订阅后的独立回读。重复写入相同目标时只核对应答和回读。若同时指定 `--hold`，完成核对后重新订阅。快速连续变化可能合并通知。建议逐次测试，在核对期间暂停其他写入。
- 退出码 0 表示所选操作完成，1 表示检查失败，3 表示目标版本已被其他更新推进、结果无法独立核实。工具不会重发未确认的写入。空载开发板可在关灯时验证亮度和色温，不代表实际光输出。

主机模拟回归不访问蓝牙，也不需要安装 Bleak。

```sh
"$PY" -B -m unittest discover -s tests/ble -p test_xh_ble.py
```
