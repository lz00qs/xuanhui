import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
// Keep compatibility with Flutter releases bundling Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr/qr.dart';
import 'package:url_launcher/url_launcher.dart';

import 'credential_store.dart';
import 'design.dart';
import 'desktop_controls.dart';
import 'lamp_connection.dart';
import 'lamp_controller.dart';

class SectionPair extends StatelessWidget {
  const SectionPair(
    this.left,
    this.right, {
    super.key,
    this.leftFlex = 1,
    this.rightFlex = 1,
  });
  final Widget left;
  final Widget right;
  final int leftFlex;
  final int rightFlex;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) {
      if (size.maxWidth < 550) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [left, const SizedBox(height: 16), right],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: leftFlex, child: left),
          const SizedBox(width: 16),
          Expanded(flex: rightFlex, child: right),
        ],
      );
    },
  );
}

Widget sectionTitle(BuildContext context, String title, {Widget? trailing}) {
  final t = DeskTokens.of(context);
  return Row(
    children: [
      Expanded(
        child: Text(title, style: t.type(18, weight: FontWeight.w700)),
      ),
      ?trailing,
    ],
  );
}

Widget fieldLabel(BuildContext context, String label) => Padding(
  padding: const EdgeInsets.only(bottom: 5),
  child: Text(
    label,
    style: DeskTokens.of(
      context,
    ).type(13, color: DeskTokens.of(context).secondary),
  ),
);

Widget readout(BuildContext context, List<(String, String)> rows) {
  final t = DeskTokens.of(context);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    decoration: t.box(color: t.subtle, radius: 8),
    child: Column(
      children: [
        for (var index = 0; index < rows.length; index++) ...[
          if (index > 0) Divider(height: 1, color: t.line),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    rows[index].$1,
                    style: t.type(13, color: t.secondary),
                  ),
                ),
                Flexible(
                  child: Text(
                    rows[index].$2,
                    textAlign: TextAlign.right,
                    style: t.type(13, mono: true),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    ),
  );
}

String unitValue(Json power, String key, num divisor, String unit) {
  final value = power[key];
  if (value is! num || value <= 0) return '—';
  final scaled = value / divisor;
  return '${scaled == scaled.roundToDouble() ? scaled.toInt() : scaled.toStringAsFixed(1)} $unit';
}

class OverviewPage extends StatelessWidget {
  const OverviewPage(
    this.controller, {
    super.key,
    required this.openPower,
    required this.connect,
  });
  final LampController controller;
  final VoidCallback openPower;
  final VoidCallback connect;

  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    final device = controller.current!;
    final state = device.light;
    final power = state?.power ?? const <String, dynamic>{};
    final powerConfig = device.powerConfig;
    final kind = state?.supplyKind ?? SupplyKind.unavailable;
    final limited = kind == SupplyKind.limited;
    final reason = power['reason']?.toString();
    final suffix = device.status['slot'] == null
        ? ''
        : ' (${device.status['slot']})';
    final details = [
      ('设备名称', device.name),
      ('连接状态', controller.linkLabel),
      ('Wi-Fi 网络', device.status['ssid']?.toString() ?? '—'),
      ('局域网地址', device.ip),
      ('运行固件', '${device.status['version'] ?? '—'}$suffix'),
    ];
    final (supplyBadge, supplyTone) = switch (kind) {
      _ when power.isEmpty => ('待回读', Tone.info),
      SupplyKind.normal => ('供电正常', Tone.success),
      SupplyKind.limited => ('供电限亮', Tone.warning),
      SupplyKind.unset => ('待设置', Tone.warning),
      SupplyKind.weak => ('仅维护', Tone.warning),
      SupplyKind.waiting => ('等待供电', Tone.info),
      SupplyKind.fault => ('输出异常', Tone.error),
      SupplyKind.unavailable => ('待回读', Tone.info),
    };
    final limitText = power.isEmpty
        ? '—'
        : switch (kind) {
            SupplyKind.normal => '未限亮',
            SupplyKind.limited => switch (reason) {
              'lamp_input_limit' => '输入功率预算',
              'power_limit' => '供电预算',
              'phase_limit' => '错相上限',
              'min_pulse' => '最小脉宽',
              _ => '供电受限',
            },
            SupplyKind.unset => '待设置灯具功率',
            SupplyKind.weak => '供电不足（仅维护）',
            SupplyKind.waiting => '等待供电稳定',
            SupplyKind.fault => '输出保护已触发',
            SupplyKind.unavailable => switch (reason) {
              'uncalibrated' => '未标定功率',
              _ => '—',
            },
          };
    final showOverviewNotice =
        device.powerUnset ||
        limited ||
        (!controller.connected && controller.error == null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DeskCard(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Wrap(
            spacing: 18,
            runSpacing: 8,
            children: [
              for (final (label, value) in details)
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 112,
                    maxWidth: 218,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Caption(label),
                      Text(
                        value,
                        style: t.type(
                          13,
                          color: label == '连接状态'
                              ? t.tone(linkTone(controller)).foreground
                              : null,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (showOverviewNotice) ...[
          const SizedBox(height: 16),
          Notice(
            device.powerUnset
                ? '尚未配置灯具功率'
                : limited
                ? '自动供电限亮'
                : controller.lightMessage,
            device.powerUnset
                ? '设置满亮、待机功率和亮度范围后即可点灯。'
                : limited
                ? '当前输出受供电预算限制，目标亮度和色温仍会保留。'
                : device.online && !device.signedIn
                ? '设备当前在线，输入管理密码登录后可控制灯光与修改配置。'
                : '通过局域网连接灯具后可读取并修改设备配置。',
            tone: !device.online && !controller.bleOnly
                ? Tone.error
                : Tone.warning,
          ),
        ],
        const SizedBox(height: 16),
        SectionPair(
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '灯光控制',
                        style: t.type(16, weight: FontWeight.w500),
                      ),
                    ),
                    const DeskBadge('与拨轮 / 网页 / HomeKit 同步'),
                  ],
                ),
                const SizedBox(height: 16),
                fieldLabel(
                  context,
                  '开关与亮度（范围 ${state?.min ?? 1}%–${state?.max ?? 100}%）',
                ),
                BrightnessCapsule(controller),
                const SizedBox(height: 18),
                TemperatureControl(controller),
                const SizedBox(height: 8),
                Row(
                  children: [
                    for (final (label, glyph, cct) in [
                      ('暖光', 'warm', 2700),
                      ('自然光', 'natural', 4000),
                      ('冷光', 'cool', 5000),
                    ]) ...[
                      if (label != '暖光') const SizedBox(width: 8),
                      Expanded(
                        child: InkWell(
                          onTap: controller.canAdjust
                              ? () => controller.commitCct(cct)
                              : null,
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            alignment: Alignment.center,
                            height: 54,
                            decoration: t.box(color: t.subtle, radius: 8),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Glyph(glyph),
                                    const SizedBox(width: 5),
                                    Text(label),
                                  ],
                                ),
                                Caption('$cct K'),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 14),
                Caption(
                  controller.connected
                      ? '${controller.lightMessage} · 拖动色温滑杆可在 2700–5000 K 间连续调节。'
                      : '拖动色温滑杆可在 2700–5000 K 间连续调节。',
                ),
                if (!controller.connected) ...[
                  const SizedBox(height: 12),
                  DeskButton(
                    controller.bleOnly
                        ? '切换至 LAN'
                        : device.online && !device.signedIn
                        ? '登录设备'
                        : '重新连接',
                    primary: true,
                    onPressed: connect,
                  ),
                ],
              ],
            ),
          ),
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '供电详情',
                        style: t.type(16, weight: FontWeight.w500),
                      ),
                    ),
                    DeskBadge(supplyBadge, tone: supplyTone),
                  ],
                ),
                const SizedBox(height: 12),
                readout(context, [
                  ('供电协议', state?.protocolLabel ?? '—'),
                  ('请求电压', unitValue(power, 'requested_mv', 1000, 'V')),
                  ('可用电流', unitValue(power, 'available_ma', 1000, 'A')),
                  (
                    '预计可用功率（估算）',
                    unitValue(power, 'input_budget_mw', 1000, 'W'),
                  ),
                  ('限亮原因', limitText),
                ]),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  color: t.subtle,
                  child: const Caption('估算口径（非硬件实测）\n按请求电压与可用电流估算预算。'),
                ),
                if (powerConfig != null) ...[
                  const SizedBox(height: 12),
                  DeskButton('调整「功率与亮度」 →', onPressed: openPower),
                ],
              ],
            ),
          ),
          leftFlex: 3,
          rightFlex: 2,
        ),
      ],
    );
  }
}

class PowerPage extends StatefulWidget {
  const PowerPage(this.controller, {super.key, required this.onQuick});
  final LampController controller;
  final VoidCallback onQuick;
  @override
  State<PowerPage> createState() => _PowerPageState();
}

class _PowerPageState extends State<PowerPage> {
  late final Json config = widget.controller.current?.powerConfig ?? {};
  late final _full = TextEditingController(text: _watts(config['full_mw']));
  late final _idle = TextEditingController(text: _watts(config['idle_mw']));
  late final _min = TextEditingController(text: '${config['min_pct'] ?? 1}');
  late final _max = TextEditingController(text: '${config['max_pct'] ?? 100}');
  String? _result;
  bool _edited = false;
  String _watts(Object? value) =>
      value is int && (config['full_mw'] as int? ?? 0) > 0
      ? (value / 1000).toStringAsFixed(1)
      : '';

  @override
  void dispose() {
    for (final input in [_full, _idle, _min, _max]) {
      input.dispose();
    }
    super.dispose();
  }

  Widget input(
    String label,
    TextEditingController text, {
    String? hint,
    String? suffix,
    String? error,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      fieldLabel(context, label),
      TextField(
        controller: text,
        enabled: !widget.controller.busy,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onChanged: (_) => setState(() {
          _edited = true;
          _result = null;
        }),
        decoration: InputDecoration(
          hintText: hint,
          suffixText: suffix,
          errorText: error,
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    final full = double.tryParse(_full.text);
    final idle = double.tryParse(_idle.text);
    final min = int.tryParse(_min.text);
    final max = int.tryParse(_max.text);
    final validFull =
        full != null &&
        full.isFinite &&
        full >= .1 &&
        full <= 1000 &&
        (full * 10 - (full * 10).round()).abs() < .0001;
    final validIdle =
        idle != null &&
        idle.isFinite &&
        idle >= 0 &&
        full != null &&
        idle < full &&
        (idle * 10 - (idle * 10).round()).abs() < .0001;
    final validRange =
        min != null && max != null && min >= 1 && min < max && max <= 100;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        sectionTitle(
          context,
          '灯具功率与亮度',
          trailing: const DeskBadge('设备端共享配置 · 写入 NVS'),
        ),
        const SizedBox(height: 16),
        SectionPair(
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'USB-C 入口整机功率（W）',
                  style: t.type(16, weight: FontWeight.w500),
                ),
                const SizedBox(height: 8),
                const Caption('更换灯具或采样电阻后，按实测功率更新。步进 0.1 W。'),
                const SizedBox(height: 14),
                input(
                  '满亮输入功率（W）',
                  _full,
                  hint: '24.0',
                  error: _edited && !validFull ? '请输入 0.1–1000 W，保留一位小数' : null,
                ),
                const SizedBox(height: 5),
                const Caption('取 100% 亮度下纯暖、混光、纯冷的最大入口功率。'),
                const SizedBox(height: 12),
                input(
                  '待机输入功率（W）',
                  _idle,
                  hint: '0.8',
                  error: _edited && !validIdle ? '待机功率必须小于满亮功率' : null,
                ),
                const SizedBox(height: 5),
                const Caption('填写关灯时的稳态输入功率。'),
              ],
            ),
          ),
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '亮度范围',
                        style: t.type(16, weight: FontWeight.w500),
                      ),
                    ),
                    DeskButton(
                      '恢复 1%–100%',
                      quiet: true,
                      accent: true,
                      onPressed: widget.controller.busy
                          ? null
                          : () {
                              setState(() {
                                _min.text = '1';
                                _max.text = '100';
                                _result = null;
                              });
                            },
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: input('最低亮度', _min, suffix: '%')),
                    const SizedBox(width: 12),
                    Expanded(child: input('最高亮度', _max, suffix: '%')),
                  ],
                ),
                const SizedBox(height: 5),
                if (!validRange)
                  Text(
                    '须满足 1 ≤ 最低亮度 < 最高亮度 ≤ 100。',
                    style: t.type(12, color: t.tone(Tone.error).foreground),
                  )
                else
                  const Caption('网页和拨轮共用，供电不足时会自动限亮。'),
                const SizedBox(height: 12),
                const Notice('保存变更时会先关灯', '功率或范围变更后，可用首页开关或拨轮重新开灯。'),
                const SizedBox(height: 12),
                DeskButton(
                  '保存并关灯',
                  primary: true,
                  onPressed:
                      widget.controller.busy ||
                          !validFull ||
                          !validIdle ||
                          !validRange
                      ? null
                      : () async {
                          final result = await widget.controller.savePower(
                            (full * 1000).round(),
                            (idle * 1000).round(),
                            min,
                            max,
                          );
                          if (mounted) setState(() => _result = result);
                        },
                ),
              ],
            ),
          ),
        ),
        if (_result case final result?) ...[
          const SizedBox(height: 12),
          Notice(
            result,
            '',
            tone: result.contains('未确认') ? Tone.warning : Tone.success,
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: DeskButton('返回快捷控灯', onPressed: widget.onQuick),
          ),
        ],
      ],
    );
  }
}

class SecretField extends StatefulWidget {
  const SecretField({
    super.key,
    required this.label,
    required this.controller,
    this.readOnly = false,
    this.enabled = true,
    this.onSubmitted,
  });
  final String label;
  final TextEditingController controller;
  final bool readOnly;
  final bool enabled;
  final VoidCallback? onSubmitted;
  @override
  State<SecretField> createState() => _SecretFieldState();
}

class _SecretFieldState extends State<SecretField> {
  bool _hidden = true;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      fieldLabel(context, widget.label),
      TextField(
        controller: widget.controller,
        enabled: widget.enabled,
        readOnly: widget.readOnly,
        obscureText: _hidden,
        autocorrect: false,
        enableSuggestions: false,
        onSubmitted: widget.onSubmitted == null
            ? null
            : (_) => widget.onSubmitted!(),
        decoration: InputDecoration(
          prefixIcon: const Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Glyph('lock'),
          ),
          suffixIcon: IconButton(
            tooltip: _hidden ? '显示密码' : '隐藏密码',
            onPressed: () => setState(() => _hidden = !_hidden),
            icon: Glyph(_hidden ? 'eye' : 'eye_off'),
          ),
        ),
      ),
    ],
  );
}

class NetworkPage extends StatefulWidget {
  const NetworkPage(this.controller, {super.key, required this.onReconnect});
  final LampController controller;
  final VoidCallback onReconnect;
  @override
  State<NetworkPage> createState() => _NetworkPageState();
}

class _NetworkPageState extends State<NetworkPage> {
  final _ssid = TextEditingController();
  final _password = TextEditingController();
  final _admin = TextEditingController();
  final _recoveryPassword = TextEditingController();
  List<Json> _networks = [];
  String? _result;
  String? _validation;
  bool _maintenance = false;
  bool _rememberAdmin = true;

  @override
  void dispose() {
    for (final field in [_ssid, _password, _admin, _recoveryPassword]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _scan() async {
    final result = await widget.controller.scanWifi();
    if (mounted && result != null) setState(() => _networks = result);
  }

  Future<void> _save(bool first) async {
    final ssid = _ssid.text;
    final wifi = utf8.encode(_password.text).length;
    final admin = utf8.encode(_admin.text).length;
    final message = ssid.isEmpty || utf8.encode(ssid).length > 32
        ? 'SSID 须为 1–32 字节'
        : wifi != 0 && (wifi < 8 || wifi > 63)
        ? 'Wi-Fi 密码须为 8–63 字节，加密网络需要填写密码'
        : first && (admin < 8 || admin > 64)
        ? '管理密码须为 8–64 字节'
        : null;
    setState(() {
      _validation = message;
      _result = null;
    });
    if (message != null) return;
    final result = await widget.controller.changeWifi(
      ssid,
      _password.text,
      _admin.text,
      rememberAdmin: _rememberAdmin,
    );
    if (!mounted) return;
    if (result != null) {
      _password.clear();
      _admin.clear();
    }
    setState(() => _result = result);
  }

  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    final device = widget.controller.current!;
    final first = !device.configured;
    final busy = widget.controller.busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        sectionTitle(
          context,
          first
              ? '首次配网（加入热点 → 2.4 GHz Wi-Fi → 管理密码）'
              : _maintenance
              ? '离线维护与恢复出厂'
              : '更换 Wi-Fi',
          trailing: first
              ? const DeskBadge('热点模式 · 192.168.4.1', tone: Tone.warning)
              : DeskButton(
                  _maintenance ? 'Wi-Fi 配置' : '离线维护热点',
                  accent: true,
                  onPressed: busy
                      ? null
                      : () async {
                          setState(() => _maintenance = !_maintenance);
                          if (_maintenance && device.maintenance == null) {
                            await widget.controller.loadMaintenance();
                          }
                        },
                ),
        ),
        const SizedBox(height: 16),
        if (_maintenance && !first)
          _recovery(device)
        else
          SectionPair(
            DeskCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '1. 选择 2.4 GHz Wi-Fi',
                          style: t.type(16, weight: FontWeight.w500),
                        ),
                      ),
                      DeskButton(
                        '重扫',
                        quiet: true,
                        accent: true,
                        icon: const Glyph('refresh'),
                        onPressed: busy ? null : _scan,
                      ),
                    ],
                  ),
                  Caption(
                    first
                        ? '先让电脑加入灯具的 XuanHui-XXXX 热点。'
                        : '当前网络  ${device.status['ssid'] ?? '未知'}',
                  ),
                  const SizedBox(height: 10),
                  for (final network in _networks) ...[
                    InkWell(
                      onTap: busy
                          ? null
                          : () => setState(() {
                              _ssid.text = network['ssid'].toString();
                            }),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: t.box(
                          color: _ssid.text == network['ssid']
                              ? t.accentSoft
                              : t.subtle,
                          stroke: _ssid.text == network['ssid']
                              ? t.accent
                              : t.border,
                          radius: 8,
                        ),
                        child: Row(
                          children: [
                            Glyph(
                              (network['rssi'] as num? ?? -100) > -60
                                  ? 'wifi_strong'
                                  : 'wifi',
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(network['ssid'].toString()),
                                  Caption(
                                    '2.4 GHz · ${network['locked'] == true ? '加密' : '开放'} · ${network['rssi'] ?? '—'} dBm',
                                  ),
                                ],
                              ),
                            ),
                            Glyph(
                              network['locked'] == true ? 'lock' : 'unlock',
                            ),
                            const SizedBox(width: 7),
                            Glyph(
                              _ssid.text == network['ssid'] ? 'check' : 'next',
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  fieldLabel(context, '网络名称（SSID，支持手动输入隐藏网络）'),
                  TextField(
                    controller: _ssid,
                    enabled: !busy,
                    onChanged: (_) => setState(() => _validation = null),
                    decoration: const InputDecoration(
                      hintText: '输入或选择 2.4 GHz 网络',
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Caption('SSID 区分大小写。'),
                ],
              ),
            ),
            DeskCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    first ? '2. 填写凭证并设置管理密码' : '2. 填写网络凭证',
                    style: t.type(16, weight: FontWeight.w500),
                  ),
                  const SizedBox(height: 12),
                  SecretField(
                    label: 'Wi-Fi 密码',
                    controller: _password,
                    enabled: !busy,
                  ),
                  if (first) ...[
                    const SizedBox(height: 10),
                    SecretField(
                      label: '设备管理密码（无需用户名）',
                      controller: _admin,
                      enabled: !busy,
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: t.box(color: t.subtle, radius: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('记住此设备密码'),
                                Caption(
                                  '保存到${credentialStorageLabel()}，配网切回局域网后自动登录',
                                ),
                              ],
                            ),
                          ),
                          DeskToggle(
                            value: _rememberAdmin,
                            label: '记住此设备密码',
                            onChanged: busy
                                ? null
                                : (value) =>
                                      setState(() => _rememberAdmin = value),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Notice(
                    first ? '配网成功后热点自动关闭' : '换网时连接会短暂中断',
                    '请让电脑连接目标 Wi-Fi，再通过设备地址重新进入管理。',
                  ),
                  if (_validation case final error?) ...[
                    const SizedBox(height: 7),
                    Text(
                      error,
                      style: t.type(13, color: t.tone(Tone.error).foreground),
                    ),
                  ],
                  const SizedBox(height: 12),
                  DeskButton(
                    busy ? '正在连接…' : '保存并连接 →',
                    primary: true,
                    onPressed: busy ? null : () => _save(first),
                  ),
                ],
              ),
            ),
          ),
        if (_result case final result?) ...[
          const SizedBox(height: 14),
          Notice('网络连接结果', result),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: DeskButton('重新连接设备', onPressed: widget.onReconnect),
          ),
        ],
      ],
    );
  }

  Widget _recovery(DesktopLamp device) {
    final data = device.maintenance;
    _recoveryPassword.text = data?['password']?.toString() ?? '';
    return SectionPair(
      DeskCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '离线维护热点（WPA2）',
              style: DeskTokens.of(context).type(16, weight: FontWeight.w500),
            ),
            const SizedBox(height: 10),
            const Caption('设备持续连不上路由器时会自动开启维护热点。'),
            const SizedBox(height: 10),
            readout(context, [
              ('热点名称', data?['ssid']?.toString() ?? '—'),
              ('管理地址', 'http://${data?['ip'] ?? '192.168.4.1'}'),
            ]),
            const SizedBox(height: 10),
            SecretField(
              label: '热点密码',
              controller: _recoveryPassword,
              readOnly: true,
              enabled: data != null,
            ),
            const SizedBox(height: 12),
            const Notice('离线维护连接指引', '连接维护热点，打开管理地址，使用原管理密码登录换网或更新固件。'),
          ],
        ),
      ),
      DeskCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '恢复出厂（实体 SW1）',
              style: DeskTokens.of(context).type(16, weight: FontWeight.w500),
            ),
            const SizedBox(height: 10),
            readout(context, [
              ('设备正常且空闲', '长按 SW1（BOOT）'),
              ('5 秒反馈', '主灯轻闪一次'),
              ('8 秒至不足 13 秒', '轻闪两次后松开'),
              ('提前松开或按满 13 秒', '自动取消'),
            ]),
            const SizedBox(height: 12),
            const Notice(
              '请在正常运行时操作',
              '恢复出厂会清除 Wi-Fi、密码、功率与 HomeKit 配对。切勿按住 SW1 上电。',
              tone: Tone.warning,
            ),
          ],
        ),
      ),
    );
  }
}

class HomeKitPage extends StatefulWidget {
  const HomeKitPage(this.controller, {super.key});
  final LampController controller;
  @override
  State<HomeKitPage> createState() => _HomeKitPageState();
}

class _HomeKitPageState extends State<HomeKitPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.controller.current?.homeKit == null) {
        unawaited(widget.controller.loadHomeKit());
      }
    });
  }

  Future<void> _confirm(String title, String detail, Json change) async {
    final accepted = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(detail),
        actions: [
          DeskButton('取消', onPressed: () => Navigator.pop(context, false)),
          DeskButton(
            '确认并重启',
            primary: true,
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
    if (accepted == true && mounted) {
      await widget.controller.loadHomeKit(change);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    final h = widget.controller.current?.homeKit;
    final enabled = h?['enabled'] == true;
    final paired = h?['paired'] == true;
    final name = h?['name']?.toString() ?? '玄晖';
    final visible = enabled && h?['online'] == true && !paired;
    final payload = h?['payload']?.toString() ?? '';
    final code = h?['code']?.toString() ?? '';
    final busy = widget.controller.busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Notice(
          'HomeKit 本地接入（用于 Home Assistant）',
          '玄晖可通过 HomeKit Device 接入 Home Assistant。',
        ),
        const SizedBox(height: 16),
        SectionPair(
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('服务状态与配件名称', style: t.type(16, weight: FontWeight.w500)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    const Expanded(child: Text('启用 HomeKit 服务')),
                    DeskToggle(
                      label: '启用 HomeKit 服务',
                      value: enabled,
                      onChanged: h == null || busy
                          ? null
                          : (value) => unawaited(
                              widget.controller.loadHomeKit({'enabled': value}),
                            ),
                    ),
                  ],
                ),
                readout(context, [
                  (
                    '当前状态',
                    h == null
                        ? '等待读取'
                        : h['failed'] == true
                        ? '服务暂不可用'
                        : !enabled
                        ? '已停用'
                        : paired
                        ? '已配对'
                        : visible
                        ? '等待配对（服务在线）'
                        : '服务离线',
                  ),
                  ('当前配件名称', name),
                ]),
                const SizedBox(height: 10),
                DeskButton(
                  '切换为 ${name == '玄晖' ? 'XuanHui' : '玄晖'}',
                  onPressed: h == null || busy
                      ? null
                      : () => _confirm('更改配件名称', '设备会先关灯并重启，保留已有配对。', {
                          'language': name == '玄晖' ? 'en' : 'zh',
                        }),
                ),
                if (paired) ...[
                  const SizedBox(height: 8),
                  DeskButton(
                    '解除全部 HomeKit 配对',
                    onPressed: busy
                        ? null
                        : () => _confirm(
                            '解除 HomeKit 配对',
                            '设备将关灯重启，并清除全部 HomeKit 控制器配对。',
                            {'unpair': true, 'confirm': true},
                          ),
                  ),
                ],
                const SizedBox(height: 12),
                const Caption(
                  '在 Home Assistant 的「设置 → 设备与服务」中选择 HomeKit Device。',
                ),
                const SizedBox(height: 8),
                DeskButton(
                  '打开 Home Assistant 集成页 ↗',
                  primary: true,
                  onPressed: () => unawaited(
                    launchUrl(
                      Uri.parse(
                        'https://www.home-assistant.io/integrations/homekit_controller/',
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '配对码与二维码',
                        style: t.type(16, weight: FontWeight.w500),
                      ),
                    ),
                    const DeskBadge('仅在线且未配对可见'),
                  ],
                ),
                const SizedBox(height: 12),
                if (visible && code.isNotEmpty) ...[
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          code,
                          style: t.type(
                            20,
                            mono: true,
                            weight: FontWeight.w700,
                          ),
                        ),
                      ),
                      DeskButton(
                        '复制',
                        quiet: true,
                        accent: true,
                        icon: const Glyph('copy'),
                        onPressed: () => unawaited(
                          Clipboard.setData(ClipboardData(text: code)),
                        ),
                      ),
                    ],
                  ),
                  if (payload.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Center(
                        child: CustomPaint(
                          size: const Size.square(150),
                          painter: _PairingCodePainter(payload),
                        ),
                      ),
                    ),
                  const Caption('完成配对后，配对码和二维码会隐藏。'),
                ] else
                  Caption(paired ? '灯具已配对。' : '服务在线且未配对时，可从这里读取配对码。'),
              ],
            ),
          ),
          leftFlex: 6,
          rightFlex: 5,
        ),
      ],
    );
  }
}

class _PairingCodePainter extends CustomPainter {
  _PairingCodePainter(this.payload);
  final String payload;
  @override
  void paint(Canvas canvas, Size size) {
    final image = QrImage(
      QrCode.fromData(data: payload, errorCorrectLevel: QrErrorCorrectLevel.M),
    );
    final pixels = (size.width / (image.moduleCount + 8)).floorToDouble();
    final origin = (size.width - image.moduleCount * pixels) / 2;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(8)),
      Paint()..color = Colors.white,
    );
    final ink = Paint()..color = const Color(0xff0a0d14);
    for (var row = 0; row < image.moduleCount; row++) {
      for (var col = 0; col < image.moduleCount; col++) {
        if (image.isDark(row, col)) {
          canvas.drawRect(
            Rect.fromLTWH(
              origin + col * pixels,
              origin + row * pixels,
              pixels,
              pixels,
            ),
            ink,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PairingCodePainter oldDelegate) =>
      payload != oldDelegate.payload;
}

class FirmwarePage extends StatefulWidget {
  const FirmwarePage(this.controller, {super.key});
  final LampController controller;
  @override
  State<FirmwarePage> createState() => _FirmwarePageState();
}

class _FirmwarePageState extends State<FirmwarePage> {
  FirmwareImage? _file;
  String? _fileError;
  bool _selecting = false;

  Future<void> _choose(int capacity) async {
    if (_selecting) return;
    setState(() => _selecting = true);
    try {
      final selection = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['bin'],
      );
      final path = selection?.files.single.path;
      if (path == null || !mounted) return;
      final image = await FirmwareImage.read(File(path), capacity);
      if (mounted) {
        setState(() {
          _file = image;
          _fileError = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _file = null;
          _fileError = lampError(error);
        });
      }
    } finally {
      if (mounted) setState(() => _selecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = DeskTokens.of(context);
    final device = widget.controller.current!;
    final status = device.status;
    final capacity = status['capacity'] as int? ?? 0;
    final file = _file;
    final run = widget.controller.firmwareRun;
    final showRun = run != null && run.device == device;
    final busy = widget.controller.busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Notice('当前升级目标 · ${device.name}（${device.ip}）', '更新时灯光会渐灭，设备重启后保持关灯。'),
        const SizedBox(height: 16),
        SectionPair(
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('分区信息与固件选择', style: t.type(16, weight: FontWeight.w500)),
                const SizedBox(height: 12),
                readout(context, [
                  ('当前运行版本', '${status['version'] ?? '—'}'),
                  (
                    '当前分区 / 目标分区',
                    '${status['slot'] ?? '—'} → ${status['target'] ?? '—'}',
                  ),
                  ('单槽分区容量上限', '${capacity ~/ 1024} KiB'),
                ]),
                const SizedBox(height: 12),
                InkWell(
                  onTap: !busy && capacity > 0 ? () => _choose(capacity) : null,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: t.box(
                      color: file == null ? t.subtle : t.accentSoft,
                      stroke: file == null ? t.border : t.accent,
                      radius: 8,
                    ),
                    child: Row(
                      children: [
                        const Glyph('file'),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                file?.name ?? '选择 .bin 固件文件',
                                overflow: TextOverflow.ellipsis,
                              ),
                              Caption(
                                file == null
                                    ? '玄晖 ESP32-C3 OTA 应用镜像'
                                    : '${(file.size / 1024).toStringAsFixed(1)} KiB · 已通过头校验',
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_fileError case final error?) ...[
                  const SizedBox(height: 8),
                  Notice('固件校验失败', error, tone: Tone.error),
                ],
              ],
            ),
          ),
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('客户端本地镜像校验', style: t.type(16, weight: FontWeight.w500)),
                const SizedBox(height: 10),
                if (file != null) ...[
                  for (final text in [
                    'ESP32-C3 应用镜像头 · 通过',
                    '应用描述符 xuanhui-hub · 通过',
                    '目标版本 ${file.version} · 通过',
                    '镜像大小在分区容量内 · 通过',
                  ])
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          const Glyph('dot_green', themed: true),
                          const SizedBox(width: 8),
                          Expanded(child: Caption(text)),
                        ],
                      ),
                    ),
                ] else
                  const Caption('选择 .bin 后校验芯片、项目、版本和大小。'),
                const SizedBox(height: 12),
                const Notice(
                  '更新期间请保持设备供电',
                  '写入备用分区并重启后，会核对当前运行镜像。',
                  tone: Tone.warning,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: DeskButton(
                        file == null ? '选择 .bin' : '更换 .bin',
                        onPressed: busy || _selecting || capacity <= 0
                            ? null
                            : () => _choose(capacity),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: DeskButton(
                        '安装并重启',
                        primary: true,
                        onPressed: busy || _selecting || file == null
                            ? null
                            : () => unawaited(widget.controller.install(file)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          leftFlex: 6,
          rightFlex: 5,
        ),
        if (showRun) ...[const SizedBox(height: 16), _progress(run)],
      ],
    );
  }

  Widget _progress(FirmwareRun run) {
    final stage = run.stage;
    final (label, tone) = switch (stage) {
      UpdateStage.uploading => ('1 / 3 · 正在上传固件', Tone.info),
      UpdateStage.installing => ('2 / 3 · 设备正在校验并写入', Tone.info),
      UpdateStage.reconnecting => ('3 / 3 · 等待重启并核对运行固件', Tone.info),
      UpdateStage.success => ('固件更新成功', Tone.success),
      UpdateStage.rollback => ('设备已回滚', Tone.warning),
      UpdateStage.unconfirmed => ('更新结果待确认', Tone.warning),
      UpdateStage.failed => ('固件更新失败', Tone.error),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Notice(label, run.detail, tone: tone),
        if (stage == UpdateStage.uploading ||
            stage == UpdateStage.installing ||
            stage == UpdateStage.reconnecting) ...[
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: stage == UpdateStage.uploading ? run.progress : null,
          ),
        ],
        if (stage == UpdateStage.unconfirmed) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: DeskButton(
              '再次检查更新结果',
              onPressed: () => unawaited(widget.controller.recheckUpdate()),
            ),
          ),
        ],
      ],
    );
  }
}
