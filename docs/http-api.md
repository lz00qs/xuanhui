# 玄晖 HTTP API 参考

玄晖控制板内置离线 HTTP 服务（默认端口 80），用于配网、控制台交互、自动化查询和局域网 OTA。通信使用明文 HTTP，请仅在可信局域网内调用。

## 通用约定

- **会话认证**：通过 `POST /api/login` 获取管理员令牌，后续受保护请求在请求头携带 `X-XH-Session: <token>`。HTTP 和 BLE 共用 4 个会话槽，令牌仅限登录时使用的通道。槽满时淘汰最近最少使用的会话。每次有效请求将空闲有效期顺延 1 小时。`POST /api/logout` 仅注销当前令牌。设备重启、恢复出厂或空闲满 1 小时后会话失效。
- **写操作防跨站头**：所有 `POST` 请求必须携带 `X-XH-Request: 1`。
- **响应语言**：可选请求头 `X-XH-Language: zh` 或 `en`（默认 `zh`），用于控制错误提示和配网状态文案，不影响 HomeKit 配件名。
- **常见错误码**：
  - `400`：JSON 格式错误、字段非法或越界（整次请求拒绝，不部分生效）
  - `401`：未登录或会话已失效
  - `403`：缺少或错误的 `X-XH-Request` 请求头、LAN 已禁用，或开发者模式未开启时上传原始 BIN
  - `409`：当前处于 OTA、换网、恢复出厂或带载试验互斥状态，或当前供电/状态不允许开灯
  - `413`：请求体超长（如 `/api/light` 超过 192 字节）
  - `503`：恢复出厂清理进行中，暂不响应读请求

## 端点一览

| 方法与路径 | 鉴权 | 适用固件 | 用途 |
| --- | --- | --- | --- |
| `GET /api/status` | 匿名 / 会话 | 全部 | 设备身份、网络、运行分区与版本，已登录时附带灯具配置与服务能力标志 |
| `GET /api/scan` | 配网 / 会话 | 全部 | 扫描周边 2.4 GHz Wi-Fi 列表 |
| `POST /api/setup` | 首次配网 / 会话 | 全部 | 首次配网（含设置管理密码）或已配网后更换 Wi-Fi |
| `POST /api/login` | 匿名 | 全部 | 使用管理密码换取会话令牌 |
| `POST /api/logout` | 会话 | 全部 | 立即注销当前管理会话 |
| `POST /api/manage` | 会话 | 默认、CH340 | 修改设备名称，申请或关闭开发者模式，启停局域网或蓝牙 |
| `GET /api/maintenance` | 会话 | 全部 | 读取维护热点的 `ssid`、`password` 和 `ip`。默认版和 CH340 版已设管理员即可读取，读取不会开启热点 |
| `GET /api/light` | 会话 | 全部 | 读取灯光目标、实际寄存器回读与供电限亮摘要 |
| `POST /api/light` | 会话 | 全部 | 提交开关、亮度与色温目标（支持单字段部分更新） |
| `POST /api/lamp-power` | 会话 | 默认固件 | 配置满亮/待机整机输入功率（mW）与亮度上下限（%） |
| `GET /api/homekit` | 会话 | 默认固件 | 读取 HomeKit 服务状态、配件名、默认名称语言、配对状态（未配对且在线时含配对码与 QR 载荷） |
| `POST /api/homekit` | 会话 | 默认固件 | 启停 HomeKit、切换默认名称语言或确认解除配对 |
| `GET /api/ble` | 会话 | 默认、CH340 | 读取蓝牙连接、绑定数量、已绑定设备列表及配对状态 |
| `POST /api/ble` | 会话 | 默认、CH340 | 启动或停止蓝牙配对，编辑客户端备注，通过 LAN 删除一台或全部已绑定设备 |
| `GET /api/pd` | 会话 | 全部 | 读取 CH224Q 寄存器快照、功率策略、灯光插值、按键与记忆诊断信息 |
| `POST /api/ota` | 会话 | 全部 | 按二进制上传 OTA 包并触发校验重启，默认版与 CH340 版使用 `.xhota` |

---

## 核心接口详解

### `GET /api/status`

无需登录即可返回核心设备身份，便于客户端核对目标设备：

- `project`：固定为 `xuanhui-hub`
- `model`：固定为 `XH-HUB-01`
- `device_id` 为完整 Wi-Fi STA MAC，12 位小写十六进制，无分隔符，如 `aabbccddeeff`。LAN 和 BLE 返回相同的标识
- `hostname`：mDNS 主机名 `xuanhui-hub-xxxx.local`，`xxxx` 为 Wi-Fi STA MAC 末四位
- `version`：应用镜像版本标识（如 `1.0.0`）
- `image`：应用描述符中的 ELF SHA-256（小写十六进制）
- `boot`：本次启动的唯一随机标识（用于区分是否发生重启）
- `slot` / `target` / `capacity` / `valid`：当前运行分区、备用 OTA 分区、单槽容量（字节）与镜像确认状态

新版默认固件、CH340 空载版和 [App 测试板](../firmware/README.md#ch340-app-测试板)还提供下列字段。管理员身份与 Wi-Fi 配置分开保存，客户端应分别检查 `admin_set` 和 `configured`。

| 字段 | 可见范围 | 含义 |
| --- | --- | --- |
| `device_name` | 登录 | 设备名称，不含自动追加的后缀。未自定义时按 `language` 使用「玄晖」或「XuanHui」。不同灯具可同名 |
| `name_sync` | 登录 | `true` 表示固件支持联动更新蓝牙、HomeKit 和 Bonjour 名称。旧固件可能缺少该字段 |
| `instance_name` | 登录 | HomeKit 配件名和 Bonjour 的 `_http._tcp`、`_hap._tcp` 实例名。完整设备名称后加一个 ASCII 空格和 Wi-Fi STA MAC 后四位（大写十六进制），如 `书房灯 EEFF` |
| `ble_name` | 登录 | 蓝牙 GAP 名称和广播扫描响应名称。取设备名称开头 24 个 UTF-8 字节内的完整字符，再加同一后缀，总长不超过 29 字节 |
| `signed_ota` | 公开 | `true` 表示支持局域网与蓝牙共用的签名包。旧设备可能缺少该字段 |
| `dev_board` | 公开 | 仅 CH340 空载版为 `true`。标准版和 App 测试板均为 `false` |
| `app_test` | 公开 | 仅 App 测试板返回 `true`，其余构建省略。客户端应同时校验版本后缀和两个板型标记 |
| `admin_set` / `authenticated` | 公开 | 已设置管理员密码 / 此次请求携带有效会话 |
| `configured` / `connecting` / `recovery_ap` | 公开 | 已保存 Wi-Fi 配置 / 正在连接 / 维护热点已开启 |
| `pair_mode` / `pair_ap` | 公开 | 配对窗口已开启 / 临时热点在窗口内可用。通过 `/api/ble` 启动配对时 `pair_mode=true`、`pair_ap=false`。SW2 同意后两者均为 `false`，请通过 `GET /api/ble` 的 `securing` 判断加密绑定是否仍在进行 |
| `setup_allowed` | 公开 | 当前允许通过首次配网热点创建管理员。判断匿名认领时请检查该字段，不能只看 `configured` |
| `lamp_power` / `homekit` / `ble` | 登录 | 灯具功率配置、HomeKit 与蓝牙能力。后两项为能力标记 |
| `lan_enabled` / `ble_enabled` | 登录 | 局域网设置和蓝牙当前启用状态。配对时 `lan_enabled=false` 仍可有临时热点，蓝牙可临时启用 |
| `ble_bonds` | 登录 | 蓝牙绑定占用的名额数，含义同 `GET /api/ble` 的 `bonds` |
| `developer` / `developer_pending` | 登录 | 已允许未签名 BIN / 正等待本地按键确认。仅前者授权上传 BIN |
| `http_stack_free` | 登录 | HTTPD 任务本次启动以来的最小剩余栈空间，单位为字节 |

### 配对窗口与 `POST /api/setup`

默认固件和 CH340 空载版仅在[按键配对窗口](user-guide.md#1-首次配网)内开放热点。上电满 3 秒后按住 SW1 3–5 秒松开，窗口最长 180 秒。短按 SW1 可提前退出。启动和长期掉线均不会自动开热点。

- 设备确认没有管理员和蓝牙绑定后，才开放 `XuanHui-XXXX`。绑定不完整或无法核实时禁止匿名配网。若蓝牙主机从未启动且启动前已核实两侧均为空，初始化重试失败后可在按键窗口内首次配网。以 `setup_allowed` 为准。通过首次配网热点提交 `{"ssid":"…","wifi":"…","admin":"…"}`，同时设置 Wi-Fi 和管理密码。
- 已有管理员或蓝牙绑定时，开放 WPA2 维护热点 `XuanHui-Recovery-XXXX`。只有蓝牙绑定时，须先用[已绑定的 BLE 管理连接](#蓝牙设备管理特征-45e70108)设置管理员。已有管理员时，即使 `configured=false`，也须先登录，再提交 `{"ssid":"…","wifi":"…"}`，沿用原管理密码。
- 热点仅在窗口内临时可用，LAN 停用时也能按键进入。配网成功后持久启用 LAN，蓝牙绑定成功后持久启用 BLE。超时、取消或失败时，请用 `status` 和 `ble` 回查实际状态。不要根据热点或广播是否可见推断设置已保存。

`ssid` 为 1–32 字节，`wifi` 为 8–63 字节，开放网络传空字符串。首次设置的 `admin` 为 8–64 字节。成功响应 `{}` 表示提交已受理。设备发起连接后最多等待约 20 秒获取 IP，成功后才保存。失败时保留原配置。通过 `status` 中的 `connecting`、`configured`、`ssid` 和 `error` 确认结果。蓝牙申请待确认、正在加密绑定或正在本地清除绑定时，提交配网返回 `409`。

### `POST /api/manage`

每次提交一个字段，成功时返回更新后的 `status`。缺少会话返回 `401`，字段错误返回 `400`。配对窗口开启、加密绑定或本地清除绑定期间，切换 LAN、BLE 或申请开发者模式返回 `409`。设备忙或关闭后会失去管理入口时也会返回 `409`。设备保存已生效的设置，重启后继续沿用。

| 请求体 | 条件与效果 |
| --- | --- |
| `{"device_name":"书房灯"}` | 名称为 1–48 字节的单行 UTF-8 字符串，不能全为空白或含控制字符。写入灯具 NVS，恢复出厂时清除。无法确认写入时返回 `503`，可通过 `status` 复核。支持 `name_sync` 的固件会在运行中更新各服务名称，保留 `device_id`、`hostname`、HomeKit 身份及已有配对 |
| `{"developer":true}` | 先退出配对，关灯并等待输出归零。首次申请后 `developer_pending=true`，保持关灯，在 60 秒内按下 SW1（BOOT）并松开，按住至少 30 ms 且少于 1 秒。进入配对模式会取消待确认的申请。随后轮询 `status`，以 `developer=true` 为准 |
| `{"developer":false}` | 取消待确认的申请或关闭开发者模式，无需按键 |
| `{"lan_enabled":false}` | 须已启用蓝牙，且至少一台已绑定客户端保持加密连接。关闭后 Wi-Fi 停止，可能收不到本次 HTTP 响应。可通过已绑定的蓝牙客户端用 `true` 恢复，或按键进入配对模式并完成配网 |
| `{"ble_enabled":false}` | 仅允许从 LAN 操作，须已启用 LAN 并完成配网。关闭后断开蓝牙连接并保留配对。可通过 LAN 用 `true` 恢复，或按键进入配对模式并完成新绑定 |

开发者模式允许安装未经签名的代码，仅在可信测试环境中按需开启。若等待窗口结束后 `developer` 仍为 `false`，不得上传 BIN。

### `POST /api/ota`

设置 `Content-Type: application/octet-stream`，发送整个文件的原始字节，`Content-Length` 为文件总字节数。需要管理员会话和写操作防跨站头。固件按内容识别格式，文件名不参与识别。

| 首字节 | 后续内容 | 准入条件 |
| --- | --- | --- |
| `01` | 镜像长度 4 B（小端）、原始镜像 SHA-256 32 B、对前 37 B 的 Ed25519 签名 64 B、原始 ESP 应用镜像 | 标准 `.xhota`。设备始终验证签名和摘要，失败时拒绝整个请求 |
| `E9` | ESP 应用镜像剩余字节 | 原始 `.bin`。新版默认及 CH340 固件仅在 `developer=true` 时接受 |

分区容量 `capacity` 按原始镜像计算，签名包可额外包含 101 B 包头。两种格式均检查 ESP32-C3、项目名 `xuanhui-hub`、板型和镜像完整性。默认版接受 `X.Y.Z`，空载版接受 `X.Y.Z-dev-no-pd`，App 测试板接受 `X.Y.Z-app-test-a`、`-b`、`-r`，三种板型不得混刷。格式、签名、摘要或板型错误返回 `400`，超出容量返回 `413`。独立台架和 BLE 实验固件保留各自原有的 LAN 镜像流程。

开始升级前须结束配对、完成或取消加密绑定，并等待临时热点关闭。热点尚未停用、正在清除本地绑定或正在换网时，升级请求可能返回 `409`。固件从进入上传处理开始计时，含包头在内的请求体须在 **10 分钟内**收齐。分片不会延长时限。传输中断或接收超时返回 `408`，保留原启动分区。

成功返回 `{"accepted":true}` 后设备会重启。若上传应答丢失，先查询 `/api/status`。确认 `boot` 已变、`slot` 等于上传前的 `target`、`valid=true`，并核对 `version` 和 `image`。其中 `image` 是应用描述符内的 ELF SHA-256，和包头内整个 BIN 的摘要用途不同。详见[签包、CLI 与旧设备迁移](../firmware/README.md#局域网-ota-与命令行)。

### `GET / POST /api/light`

`POST /api/light` 仅接受非空 JSON 对象（最多 **192 字节**），字段名区分大小写，只接受布尔与十进制正整数字面量（不接受字符串数字、小数、前导零、`null`、重复键或未知字段）。例如：

```json
{"on": true, "brightness": 60, "cct_k": 3500}
```

- 仅提交 `brightness` 或 `cct_k` 时保持当前开关意图不变；重复提交相同目标不会递增 `version`。
- 默认固件从关灯切到开灯前，先确认 `power.web_start_ready === true`。固件会在写入与下一控制周期再次校验供电。HTTP 200 仅表示目标已接收，需结合 `on`、`pending`、`output` 确认执行结果。开灯后该字段会变为 `false`。

主要响应字段说明：

| 字段 | 说明 |
| --- | --- |
| `on` / `brightness` / `cct_k` | 当前目标开关、亮度（1–100 整数，按用户范围钳制）与色温（2700–5000 整数 K） |
| `boot` / `version` | 启动标识与本次启动的目标版本号（按键、网页、HomeKit 与 BLE 共用递增） |
| `pending` / `fading` | 控制任务是否尚未采纳最新目标、当前是否处于渐变过程中 |
| `output.applied_version` / `output.sample_ms` | 控制任务上次采纳的版本号与开机毫秒时间戳 |
| `output.source` | `gpio_ledc` 表示硬件读数，`simulated` 表示 App 测试板的虚拟寄存器，采样过期返回 `unknown`。测试板的 `power` 和 `/api/pd` 也来自模拟输入 |
| `output.state` / `output.en` / `output.active` | 当前输出状态、EN 读回与有效亮灯状态（EN 高且至少一路非零计数） |
| `output.warm_count` / `output.cool_count` / `output.period` | 当前周期 LEDC 暖/冷寄存器回读值与周期（8192） |
| `power.protocol` / `power.pd_state` | 协商协议与 CH224Q 证据等级（`inferred`、`ambiguous`、`unproven` 等） |
| `power.requested_position` / `requested_mv` / `advertised_mw` / `available_ma` | 当前请求的固定 PDO 位置、电压、标称能力与 `0x50` 可用电流（非实测值） |
| `power.measured_vbus_mv` / `measured_input_ma` / `measured_input_mw` | 当前硬件均返回 `null`，入口电压、电流和功率需用仪表测量 |
| `power.input_budget_mw` / `led_budget_mw` | 估算输入预算和 LED 预算。默认固件无有效输入预算时前者为 `null`，后者始终为 `null` |
| `power.sample_offer_mw` / `pwm_cap_counts` | 按请求档位计算的供电能力及两路 PWM 合计上限（0–8192） |
| `power.scale_ppm` / `reason` / `confidence` | 线性占空比缩放比例（`1000000` 为未限亮）、限载原因（如 `lamp_input_unset`、`lamp_input_limit`、`uncalibrated`）与可信度 |
| `power.web_start_ready` / `min_pct` / `max_pct` | 表示是否允许从网页开灯，以及用户配置的亮度范围 |

### `POST /api/lamp-power`

功率字段必填，单位为整数 **mW**，亮度上下限可选。下面的示例清除原功率配置，设备将禁止常规开灯。

```json
{"full_mw": 0, "idle_mw": 0}
```

- 正常配置要求 `0 ≤ idle_mw < full_mw ≤ 1000000`。数值上限仅供解析校验，整机输入仍受 3 A 和实际 PD 合同约束，具体数值按[功率配置说明](user-guide.md#2-首次点灯与功率配置)实测填写。
- 省略 `min_pct` 与 `max_pct` 时保留已有亮度范围。两者同时传入时须为整数，满足 `1 ≤ min_pct < max_pct ≤ 100`。缺一项或越界返回 `400`。
- 功率或亮度范围变更时，固件会先关灯再保存。未变更时该接口不执行关灯。保存成功返回四个配置字段，可通过登录后的 `GET /api/status` 复核 `lamp_power`。

默认固件在其他检查通过时允许 `ambiguous` 和 `unproven` 状态参与预算计算。请求 5 / 9 V 时禁灯。请求 12 / 15 / 20 V 时，取请求档位电压与可用电流估算供电能力，电流不超过 PDO 标称值，再预留 10% 余量。设余量扣除后的输入预算为 `B`（mW），[双路计数上限](../firmware/main/power-policy.c)按下表计算。

| 条件 | `power.pwm_cap_counts` |
| --- | --- |
| 配置无效、未配置、无有效预算或 `B ≤ idle_mw` | 0 |
| `idle_mw < B < full_mw` | `floor(8192 × (B − idle_mw) / (full_mw − idle_mw))` |
| 已配置且 `B ≥ full_mw` | 8192 |

上限小于 82 计数时不允许点亮。上限达到 8192 仅表示未被供电预算限亮，实际是否满亮仍需结合目标亮度、输出计数与实测功率判断。

未配置功率时，仅配对与恢复出厂的提示灯效使用临时预算。默认固件按满亮 36,000 mW、待机 1,000 mW 计算，输入预算至少要覆盖 4,500 mW，提示亮度和双路 PWM 合计占空比均不超过 10%。此预算不写回 `lamp_power`，也不能用于常规开灯。CH340 空载版不输出提示灯效。

### `GET / POST /api/homekit`

- `GET` 响应禁止缓存，返回 `language`、`name`、`instance`、`manufacturer`、`model`、在线与配对状态。支持 `name_sync` 时，`name` 和 `instance` 均等于 `status.instance_name`。仅在已启用、在线且未配对时返回配对码与二维码载荷。
- `POST` 每次只允许执行单一操作（混合操作返回 `400`）：
  - 启停：`{"enabled": true}` 或 `{"enabled": false}`
  - 兼容旧客户端的 `{"language":"zh"}` 或 `{"language":"en"}` 仅切换默认名称语言，保留自定义名称和配对。切换会关灯重启，日常改名请用 `POST /api/manage` 的 `device_name`。
  - 解除全部配对：`{"unpair": true, "confirm": true}`（会关灯重启，清空 `xh_hap_ctrl`）

### `GET / POST /api/ble`

管理员登录后可在桌面 App「设备设置 → 蓝牙」或网页「设备管理 → 蓝牙控灯」查看状态。`GET` 和成功的 `POST` 均返回当前状态并禁止缓存。已登录的[蓝牙管理连接](#蓝牙设备管理特征-45e70108)也可通过 `ble` 端点读取相同字段。仅在设备正常运行时允许操作。

| 字段 | 说明 |
| --- | --- |
| `available` / `name` | 蓝牙服务是否就绪、广播名称。支持 `name_sync` 时，`name` 等于 `status.ble_name` |
| `connections` / `bonds` | 当前连接数（最多 2 台）、绑定占用的名额数（最多 5 个）。记录不完整时按本端与对端密钥表中较大的记录数计算 |
| `peer_labels` | `true` 表示可读取客户端系统名称和备注、修改备注。旧固件可能缺少该字段 |
| `devices` | 已绑定的客户端列表，如 `[{"id":"0-112233445566","connected":true,"name":"MacBook Pro","note":"书房电脑"}]`。`connected` 表示该客户端是否在线 |
| `devices[].name` / `devices[].note` | 客户端通过加密蓝牙连接上报的系统名称 / 管理员设置的备注。各限 48 个 UTF-8 字节，未设置时为空字符串 |
| `devices[].labels_error` | 读取名称或备注失败时为 `true`。此时保留地址和连接状态，刷新后再编辑备注 |
| `physical_pairing` | 当前固件返回 `true`，表示新客户端配对需 SW2 授权，无配对码字段 |
| `remote_pairing` | `true` 表示管理员可通过接口启动蓝牙配对。旧固件缺少此字段时用 SW1 开启窗口 |
| `ble_enabled` | 蓝牙当前是否启用，包含配对期间的临时启用 |
| `pair_ap` | 配对窗口内是否有临时 Wi-Fi 热点。通过管理接口启动配对时为 `false` |
| `pairing_slot` | 为 `true` 表示固件支持开窗时为新设备预留连接。字段缺失或为 `false` 时，满两台需手动断开一台 |
| `pair_mode` / `remaining_s` | 配对模式是否开启、窗口剩余秒数，最长 180 秒 |
| `pending` | 是否有蓝牙申请等待 SW2 确认 |
| `securing` | SW2 已同意，正在完成加密绑定。此时 `pair_mode=false`、`pending=false`、`remaining_s=0`。最长 30 秒，且不超过原窗口截止时间 |
| `local_bond_clear` | 固件是否支持在灯具上清除全部蓝牙绑定。字段缺失时请使用 LAN 管理 |
| `incomplete_bonds` | 本端与对端记录不匹配，或无法确认绑定存储状态。即使 `bonds=0` 也应先核查 |
| `stack_free` | 当前启动以来采到的 NimBLE Host 最小剩余栈空间，单位为字节 |

`devices[].id` 由地址类型（`0`–`3`）、连字符 `-` 和 12 位小写十六进制 BLE 绑定身份地址组成。编辑备注或删除时原样传回列表中的 `id`。灯具自身使用 `status.device_id` 标识。名称和备注仅供显示，允许重名。旧固件缺少 `devices` 时仍可读取 `bonds` 和解除全部配对。

灯具按 `id` 在 NVS 中分别保存系统名称和备注。两个字段都须使用单行 UTF-8，不得全为空白或含控制字符。仅清除备注时可写入空字符串。桌面端优先显示备注，其次显示系统名称，两者都为空时显示「未知设备」。更新系统名称不会覆盖备注。解除单台配对时同步清除该客户端的名称和备注，解除全部配对或恢复出厂时清除全部记录。

支持 `pairing_slot` 的固件在配对窗口内、绑定存储可用且 `bonds < 5` 时为新设备预留 1 条连接。开窗时已有两台在线则断开较早连接的一台，窗口内只允许一台旧设备在线。窗口结束后恢复双连接，新绑定的设备继续占用其连接。`bonds = 5` 时通过 SW1 开窗不会断开旧设备，也不能添加新设备。客户端须通过配对特征判断能否申请。

首次蓝牙连接的申请与确认流程见[公开配对特征](../firmware/README.md#按键配对特征-45e70109)。每次 `POST` 只接受下列一种操作。请求超时后先用 `GET` 核对状态，避免重复写入。

| 请求体 | 操作 |
| --- | --- |
| `{"pair":true}` | 先关灯，再通过 LAN 或已绑定的蓝牙管理连接开启最长 180 秒的蓝牙配对窗口。Wi-Fi 热点保持关闭。仍需在灯具上用 SW2 确认，短按 SW1 可提前退出 |
| `{"pair":false}` | 退出配对模式或取消尚未完成的加密绑定，停止已开启的临时热点，保留已有绑定 |
| `{"id":"0-112233445566","note":"书房电脑"}` | 通过 LAN 或已登录的蓝牙管理连接修改指定客户端的备注。传 `{"id":"0-112233445566","note":""}` 清除备注，保留系统名称 |
| `{"remove":"0-112233445566","confirm":true}` | 仅允许通过已启用的 LAN 操作，按 `devices[].id` 解除一台客户端的绑定。该客户端在线时会断开，其他绑定保留 |
| `{"clear":true,"confirm":true}` | 仅允许通过已启用的 LAN 操作，断开连接并解除所有蓝牙配对 |

灯亮着、绑定名额已满、绑定记录不完整或已有配对窗口时，启动配对返回 `409`。退出配对后不会自动开灯。配对窗口开启或正在加密绑定时，删除单台设备返回 `409`。指定的 `id` 格式正确但未找到对应绑定时返回 `404`，请刷新设备列表。

重新配对前，请在被删除客户端的系统蓝牙设置中忽略这盏灯。清除请求排队超过 3 秒会撤销。已开始执行时最多再等 3 秒。收到 `503` 或未收到结果时，先回查 `available`、`devices`、`bonds` 和 `incomplete_bonds`，部分记录可能已清除。若设备无法确认删除已写入存储，请重启灯具后重新检查。

**本地清除**　需要 `local_bond_clear=true`，且设备已满 5 条绑定或有不完整记录。开启配对窗口后，确认尚无待处理的配对请求，松开所有按键。将 SW2 向远离 Type-C 口的一侧拨住至少 6 秒，松开半秒。自首次松开起，10 秒内再向同侧拨住满 2 秒。灯具退出配对并异步清除全部蓝牙绑定，保留其他设置。蓝牙管理接口不能代替这组按键操作。

### 蓝牙设备管理特征 45e70108

[控灯服务](../firmware/README.md#ble-控灯协议)中的可选特征 `45e70108-a18b-4c70-b0c3-719a2211550f` 支持有应答写和读取。仅接受已绑定、使用 16 字节密钥的加密连接。受保护的管理操作仍需登录。BLE 令牌只在登录时的那条连接上有效，其他蓝牙客户端和 HTTP 请求均不能使用或注销它。断开连接会清除这条连接上的全部会话，重连后需重新登录。

**按连接串行请求。** 每条连接最多保留一条请求和对应响应。所有头字段都是小端无符号 16 位整数，偏移和长度均按 UTF-8 字节计算，不含帧头。分片可以跨越多字节字符，收齐后再解码。

| 方向 | 帧头 | 负载 |
| --- | --- | --- |
| 有应答写入 | `id, offset, length`，共 6 B | 非空 JSON 片段，每帧最多 `MTU - 9` B，整个请求 1–1024 B |
| 读取 | `id, code, offset, length`，共 8 B | 每帧最多 `min(MTU - 10, 232)` B。成功为 UTF-8 JSON，最多 8192 B。错误为 UTF-8 文本 |

1. 选用非零 `id`，从 `offset=0` 开始连续写入，所有片段保持同一 `id` 和请求总长度 `length`。逐帧等待 ATT 应答。收齐请求后设备异步执行，写成功仅说明已接收。
2. 重复读取该特征。`code=0` 表示仍在处理，本帧只有头部，稍后继续读。`code=200` 表示成功，其他非零值使用 HTTP 状态码语义。响应 `length` 为响应体总字节数。每次核对 `id`、连续偏移和总长度。
3. 读取会推进设备端偏移，读完末帧即释放。每次访问刷新 15 秒空闲期限。断开、超时或新请求首帧会丢弃未完成的分片或未读完的响应。上一请求正在执行时发送新首帧返回 ATT `0x81`。写入或读取结果不明时应先回查实际状态，避免重复执行。

请求为一个 JSON 对象。`endpoint` 只写端点名，省略 `/api/`。省略 `body` 对应读取，传入对象对应写入。受保护请求在 `token` 中传入登录返回的令牌。以下示例分别读取公开状态和已登录状态。

```json
{"endpoint":"status"}
```

```json
{"endpoint":"status","token":"<管理员令牌>"}
```

| 端点 | 支持的操作 |
| --- | --- |
| `status` | 返回灯具的 `device_id` 和当前客户端的 `ble_peer_id`，无需管理员令牌。`ble_client_name=true` 表示支持上报本机系统名称。附带有效会话时可读取灯具的 `device_name` 等管理字段 |
| `client-name` | 仅限已绑定的加密蓝牙连接，无需管理员令牌。传 `{"name":"MacBook Pro"}` 更新当前客户端的系统名称，成功返回 `{"saved":true}` |
| `login` / `logout` | 登录传 `body` 为 `{"password":"<管理密码>"}`，注销传 `{}` 并携带令牌 |
| `manage` | 已绑定且设备尚无管理员时，可传 `{"admin":"<8–64 字节管理密码>"}` 首次设置管理员，随后需单独登录。登录后可通过 `{"device_name":"书房灯"}` 改名，也可切换 LAN 和开发者模式，蓝牙开关由 LAN 管理 |
| `setup` / `lamp-power` | 登录后写入。配网传 `ssid` 与 `wifi`。在按键配对窗口外须先启用 LAN |
| `scan` | 登录后按需扫描 2.4 GHz 网络，返回 `{"networks":[...]}`，数组元素同 HTTP 扫描接口。须已启用 LAN 或临时热点已开启 |
| `light` / `pd` / `maintenance` | 登录后读取。灯光写入走 `45e70103` |
| `homekit` / `ble` | 登录后管理 HomeKit，或查看已绑定设备和配对状态、编辑客户端备注、启动或停止蓝牙配对。删除一台或全部蓝牙绑定仅限已启用的 LAN |

**本机绑定身份**　配对成功或蓝牙重连后，先读取 `status`。固件从已绑定的加密连接取得客户端的蓝牙地址类型和身份 MAC，组成 `ble_peer_id`，例如 `1-112233445566`。该值与 [`GET /api/ble`](#get--post-apible) 的 `devices[].id` 格式相同。HTTP 的 `GET /api/status` 不返回此字段，旧固件也可能缺少此字段。

客户端按灯具的 `device_id` 保存本机的 `ble_peer_id`。经 LAN 核对时，在完整的 `devices` 列表中匹配整个标识，包括地址类型。`connected=false` 只表示当前离线。缺少本机标识时，其他设备的绑定不能证明本机已配对。服务未就绪、记录不完整或仍在加密绑定时，保留记录并稍后复核。无需 LAN 也可通过[配对特征](../firmware/README.md#按键配对特征-45e70109)核对当前蓝牙连接。

**上报名称**　仅当 `ble_client_name=true` 且能取得本机名称时，才发送 `{"endpoint":"client-name","body":{"name":"MacBook Pro"}}`。名称限 1–48 个 UTF-8 字节。请求中不传 `id`，不能指定其他设备或修改备注。LAN 不提供名称上报接口。

管理通道不提供二进制 OTA 上传。蓝牙升级走 [`45e70105` 和 `45e70106`](../firmware/README.md#协议与失败处理)。

### `GET /api/pd`

只读返回板级诊断快照（不直接阻塞 I²C 总线），包含：

- 顶层 CH224Q 状态：`address`、`reg09`、`reg50`、`reg60_8f`（十六进制能力帧）、`requested_mv`、`available_ma`、`writes`、`io_errors`
- `power`：预算、限制原因、命令值、寄存器回读、低亮 PDM 统计（`pdm_channel`、`pdm_density`、`pdm_pulses`、`pdm_cycles`、`pdm_late`、`pdm_mismatches`）及 `dim_checks` / `dim_faults`
- `/api/pd` 中的 `power.sample_budget_mw`、`power.sample_pwm_cap` 对应 `GET /api/light` 中的 `power.input_budget_mw`、`power.pwm_cap_counts`。诊断接口在预算为零时将 `sample_budget_mw` 表示为 `null`。
- `light` 提供灯控插值中间值，`sw1` 和 `sw2` 分别记录 BOOT 按键与拨轮的状态和计数，`memory` 记录 NVS 偏好写入及待写状态。

顶层 `state=board_error` 表示请求新供电档位前未能确认输出已关闭。固件不会发出本次请求，至少等待 2 秒，确认输出已关闭后重新采样。若 `power.state=board_fault`，输出故障已锁定。上电满 3 秒，退出配对并确认关灯后，单独按住 SW1 约 2 秒再松开。仅当 EN 读回为低且设备空闲时才会重启，保留设置并保持关灯。

## 客户端集成建议

- 首次连接时保存 `device_id`，重连时先核对该标识再使用已保存的凭据。`device_name` 仅用于显示。旧固件缺少这两个字段时，沿用原有的局域网身份检查或系统蓝牙标识。
- 拖动滑杆时建议保持 **最多 1 个在途 `POST /api/light`**，拖动期间每约 120 ms 合并一次最新编辑，松手后立即提交最终值。
- 常规空闲轮询间隔建议 1000 ms，处于升压、渐变或 `pending=true` 时可缩短至 ~240 ms。
- 发生超时或断线后，先 `GET /api/light` 核对当前状态与 `boot`，再决定是否继续写入，避免覆盖实体按键或 HomeKit 的最新输入。
