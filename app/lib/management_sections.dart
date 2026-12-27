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

import 'ble_update.dart' show BlePackage;
import 'ble_views.dart';
import 'credential_store.dart';
import 'design.dart';
import 'desktop_controls.dart';
import 'lamp_connection.dart';
import 'lamp_controller.dart';
import 'native_panel.dart' show desktopChannel;

part 'device_access.dart';
part 'firmware_page.dart';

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
      if (size.maxWidth < 490 || isMobileLayout(context)) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [left, const SizedBox(height: 12), right],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: leftFlex, child: left),
          const SizedBox(width: 12),
          Expanded(flex: rightFlex, child: right),
        ],
      );
    },
  );
}

Widget sectionTitle(String title, {Widget? trailing}) {
  const t = DeskTokens();
  return Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 8,
    runSpacing: 6,
    children: [
      Semantics(
        header: true,
        child: Builder(
          builder: (context) => Text(
            title,
            style: t.type(
              isMobileLayout(context) ? 17 : 15,
              weight: FontWeight.w700,
            ),
          ),
        ),
      ),
      ?trailing,
    ],
  );
}

Widget fieldLabel(String label) => Padding(
  padding: const EdgeInsets.only(bottom: 4),
  child: Builder(
    builder: (context) => Text(
      label,
      style: const DeskTokens().type(
        isMobileLayout(context) ? 14 : 12,
        color: const DeskTokens().secondary,
      ),
    ),
  ),
);

Widget readout(List<(String, String)> rows) {
  const t = DeskTokens();
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
    decoration: t.box(color: t.subtle, radius: 6),
    child: Builder(
      builder: (context) {
        final mobile = isMobileLayout(context);
        final fontSize = mobile ? 14.0 : 12.0;
        final stacked =
            mobile && MediaQuery.textScalerOf(context).scale(fontSize) >= 18;
        Widget entry(String label, String value) {
          final keyText = Text(
            label,
            style: t.type(fontSize, color: t.secondary),
          );
          final valueText = Text(
            value,
            textAlign: mobile ? TextAlign.start : TextAlign.right,
            style: t.type(fontSize, mono: true),
          );
          final Widget pair;
          if (!mobile) {
            pair = Row(
              children: [
                Expanded(child: keyText),
                const SizedBox(width: 8),
                Expanded(child: valueText),
              ],
            );
          } else if (stacked) {
            pair = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [keyText, const SizedBox(height: 4), valueText],
            );
          } else {
            pair = Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 4,
              children: [keyText, valueText],
            );
          }
          return MergeSemantics(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: mobile ? 10 : 6),
              child: pair,
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var index = 0; index < rows.length; index++) ...[
              if (index > 0) Divider(height: 1, color: t.line),
              entry(rows[index].$1, rows[index].$2),
            ],
          ],
        );
      },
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
  const OverviewPage(this.controller, {super.key, required this.connect});
  final LampController controller;
  final VoidCallback connect;

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final mobile = isMobileLayout(context);
    final device = controller.current!;
    final state = device.light;
    final supply = device.supply;
    final power = supply?.power ?? const <String, dynamic>{};
    final kind = supply?.supplyKind ?? SupplyKind.unavailable;
    final limited = kind == SupplyKind.limited;
    final reason = power['reason']?.toString();
    final ble = device.isBle && controller.connected;
    final ota = ble ? controller.bleStatus : null;
    final version =
        device.status['version'] ?? (ble ? controller.bleVersion : null);
    final slot =
        device.status['slot'] ?? (ota == null ? null : 'ota_${ota.slot}');
    final ssid = device.status['ssid']?.toString();
    final rangeKnown = !device.isBle || device.powerConfig != null;
    final (supplyBadge, supplyTone) = switch (kind) {
      _ when ble && !controller.supportsManagement => ('暂不可用', Tone.neutral),
      _
          when !controller.adminAvailable &&
              device.online &&
              device.requiresLogin =>
        ('登录后查看', Tone.neutral),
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
        (!device.isBle && !controller.connected && controller.error == null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(device.name, style: t.type(20, weight: FontWeight.w600)),
        ),
        const SizedBox(height: 5),
        if (mobile && controller.connected && state != null)
          Caption(
            '${state.on ? '已开灯' : '已关灯'} · ${state.brightness}% · ${state.cct} K',
          )
        else if (!mobile)
          Text('控制灯光，查看连接和供电状态。', style: t.type(12, color: t.secondary)),
        if (showOverviewNotice) ...[
          const SizedBox(height: 12),
          Notice(
            device.powerUnset
                ? '尚未配置灯具功率'
                : limited
                ? '自动供电限亮'
                : controller.lightMessage,
            device.powerUnset
                ? '请在「设备设置 → 功率与亮度」配置满亮功率、待机功率和亮度范围。'
                : limited
                ? '当前输出受供电预算限制，目标亮度和色温仍会保留。'
                : device.online && !device.signedIn
                ? '登录设备后可控制灯光与修改配置。'
                : '连接灯具所在的局域网后可读取并修改设备配置。',
            tone: !device.online && !controller.bleOnly
                ? Tone.error
                : Tone.warning,
          ),
        ],
        const SizedBox(height: 14),
        SectionPair(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!mobile)
                DeskCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      sectionTitle(
                        '灯光控制',
                        trailing: LampPowerButton(controller),
                      ),
                      const SizedBox(height: 10),
                      // Preserve the overview, but end drags on the old link.
                      LightControlGroup(
                        controller,
                        key: ValueKey(device.address),
                        compact: true,
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          for (final (label, glyph, cct) in const [
                            ('暖光', 'warm', 2700),
                            ('自然光', 'natural', 4000),
                            ('冷光', 'cool', 5000),
                          ]) ...[
                            if (label != '暖光') const SizedBox(width: 6),
                            Expanded(
                              child: Tooltip(
                                message: '$cct K',
                                child: DeskButton(
                                  label,
                                  icon: Glyph(glyph),
                                  onPressed: controller.canAdjust
                                      ? () => controller.commitCct(cct)
                                      : null,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 8),
                      Caption(
                        !controller.connected
                            ? '连接设备后可调节灯光。'
                            : rangeKnown && state != null
                            ? '${controller.lightMessage} · 亮度范围 ${state.min}%–${state.max}%'
                            : controller.lightMessage,
                      ),
                      if (device.demo && !controller.adminAvailable) ...[
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerRight,
                          child: DeskButton('切换至 LAN', onPressed: connect),
                        ),
                      ],
                    ],
                  ),
                ),
              if (!device.demo) ...[
                if (!mobile) const SizedBox(height: 12),
                DeviceLoginCard(controller, device, connect: connect),
              ] else if (mobile && !controller.adminAvailable)
                DeskButton('切换至 LAN', onPressed: connect),
            ],
          ),
          DeskCard(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                sectionTitle('连接与供电'),
                const SizedBox(height: 8),
                readout([
                  ('连接状态', controller.linkLabel),
                  if (controller.appTestBoard) ('App 测试板', '供电和灯光输出均为模拟值'),
                  if (mobile && rangeKnown && state != null)
                    ('亮度范围', '${state.min}%–${state.max}%'),
                  if (mobile && device.isBle) ('蓝牙标识', device.bleId),
                  if (mobile && device.status['ble_bonds'] != null)
                    ('蓝牙绑定', "${device.status['ble_bonds']}/5"),
                  (
                    'Wi-Fi 网络',
                    ssid != null && ssid.isNotEmpty
                        ? ssid
                        : device.configured
                        ? '—'
                        : '未配网',
                  ),
                  ('局域网地址', device.ip),
                  (
                    '运行固件',
                    [version ?? '—', if (slot != null) '($slot)'].join(' '),
                  ),
                  if (mobile && ota != null)
                    (ota.dev ? '空载开发板' : '启动状态', ota.valid ? '已确认' : '未确认'),
                ]),
                const SizedBox(height: 10),
                sectionTitle(
                  '供电详情',
                  trailing: DeskBadge(supplyBadge, tone: supplyTone),
                ),
                const SizedBox(height: 8),
                readout([
                  ('供电协议', supply?.protocolLabel ?? '—'),
                  ('请求电压', unitValue(power, 'requested_mv', 1000, 'V')),
                  ('可用电流', unitValue(power, 'available_ma', 1000, 'A')),
                  ('预计可用功率', unitValue(power, 'input_budget_mw', 1000, 'W')),
                  ('限亮原因', limitText),
                ]),
                if (ble && controller.adminAvailable)
                  Align(
                    alignment: Alignment.centerRight,
                    child: DeskButton(
                      '刷新供电信息',
                      quiet: true,
                      accent: true,
                      onPressed: controller.busy
                          ? null
                          : controller.refreshManagement,
                    ),
                  ),
              ],
            ),
          ),
          leftFlex: 5,
          rightFlex: 3,
        ),
      ],
    );
  }
}

class RememberPassword extends StatelessWidget {
  const RememberPassword({
    super.key,
    required this.value,
    required this.onChanged,
  });
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: t.box(color: t.subtle, radius: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('记住此设备密码'),
                Caption(
                  value
                      ? '保存到${credentialStorageLabel()}，局域网和蓝牙共用。'
                      : '仅在本次使用期间共用，退出登录或关闭应用后清除。',
                ),
              ],
            ),
          ),
          DeskToggle(value: value, label: '记住此设备密码', onChanged: onChanged),
        ],
      ),
    );
  }
}

class DeviceLoginCard extends StatelessWidget {
  const DeviceLoginCard(
    this.controller,
    this.device, {
    super.key,
    required this.connect,
    this.title = '设备登录',
  });
  final LampController controller;
  final DesktopLamp device;
  final VoidCallback connect;
  final String title;

  String get _caption {
    if (controller.canResumeOfflineBle(device)) {
      return '局域网暂不可用。可恢复这盏灯已暂停的蓝牙自动重连。';
    }
    if (device.isBle) {
      if (device.bleBondLost) return '本机蓝牙配对已失效。请在系统蓝牙设置中忽略旧配对，再重新配对。';
      if (!controller.connected) return controller.lightMessage;
      if (!controller.supportsManagement) return '可通过蓝牙控灯，当前固件不支持蓝牙管理。';
      if (device.status['admin_set'] is! bool) return '未能读取管理员状态，请刷新重试。';
      if (device.status['admin_set'] == false) return '创建管理员后可查看供电详情和修改设备设置。';
    }
    if (device.hasSavedPassword) {
      return '此灯具的密码保存在${credentialStorageLabel()}。忘记密码不会更改灯具上的管理密码。';
    }
    if (controller.canReusePassword(device)) return '管理密码仅在本次使用期间有效，局域网和蓝牙共用。';
    if (device.isBle && !controller.adminAvailable) {
      return '已可通过蓝牙控灯。登录后可查看供电详情和修改设备设置。';
    }
    return '此灯具的管理密码未保存在本机。';
  }

  @override
  Widget build(BuildContext context) {
    final busy = controller.busy;
    final ble = device.isBle;
    final refresh = ble && device.status['admin_set'] is! bool;
    return DeskCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          sectionTitle(title),
          const SizedBox(height: 6),
          Caption(_caption),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.end,
            children: [
              if (ble) BleConnectionActions(controller),
              if (controller.canResumeOfflineBle(device))
                DeskButton(
                  '恢复蓝牙重连',
                  onPressed: busy
                      ? null
                      : () => controller.resumeSavedBle(device),
                ),
              if (!controller.adminAvailable &&
                  (!ble || controller.supportsManagement))
                DeskButton(
                  switch (device) {
                    _ when refresh => '刷新管理状态',
                    _ when ble && device.status['admin_set'] == false =>
                      '创建管理员',
                    _ when !device.online => '重新连接',
                    _ => '登录设备',
                  },
                  primary: true,
                  onPressed: busy
                      ? null
                      : refresh
                      ? controller.refreshManagement
                      : connect,
                ),
              if (controller.adminAvailable)
                DeskButton(
                  '退出登录',
                  icon: const Glyph('logout', themed: true),
                  onPressed: busy ? null : controller.logout,
                ),
              if (device.hasSavedPassword)
                DeskButton(
                  '忘记已保存密码',
                  danger: true,
                  onPressed: busy
                      ? null
                      : () => unawaited(controller.forgetSavedPassword(device)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// A transport handoff may keep an editor mounted. Only a full, verified
// station MAC allows an in-memory draft to move between connections.
bool _sameLamp(DesktopLamp a, DesktopLamp b) =>
    a == b || (a.deviceId != null && a.deviceId == b.deviceId);

class PowerPage extends StatefulWidget {
  const PowerPage(this.controller, {super.key, required this.onQuick});
  final LampController controller;
  final VoidCallback onQuick;
  @override
  State<PowerPage> createState() => _PowerPageState();
}

class _PowerPageState extends State<PowerPage> {
  late DesktopLamp _source;
  final _full = TextEditingController();
  final _idle = TextEditingController();
  final _min = TextEditingController();
  final _max = TextEditingController();
  String? _result;
  bool _edited = false;

  void _readConfig() {
    final config = _source.powerConfig ?? {};
    String watts(Object? value) =>
        value is int && (config['full_mw'] as int? ?? 0) > 0
        ? (value / 1000).toStringAsFixed(1)
        : '';
    _full.text = watts(config['full_mw']);
    _idle.text = watts(config['idle_mw']);
    _min.text = '${config['min_pct'] ?? 1}';
    _max.text = '${config['max_pct'] ?? 100}';
  }

  @override
  void initState() {
    super.initState();
    _source = widget.controller.current!;
    _readConfig();
  }

  @override
  void didUpdateWidget(PowerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.controller.current!;
    if (_source == next) return;
    if (!_sameLamp(_source, next)) _edited = false;
    _source = next;
    _result = null;
    if (!_edited) _readConfig();
  }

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
      fieldLabel(label),
      TextField(
        controller: text,
        enabled: !widget.controller.busy,
        keyboardType: TextInputType.numberWithOptions(decimal: suffix != '%'),
        textInputAction: text == _max
            ? TextInputAction.done
            : TextInputAction.next,
        onChanged: (_) => setState(() {
          _edited = true;
          _result = null;
        }),
        decoration: InputDecoration(
          hintText: hint,
          suffixText: suffix,
          errorText: error,
          errorMaxLines: 4,
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    // Some mobile decimal keyboards only offer a comma.
    final full = double.tryParse(_full.text.replaceAll(',', '.'));
    final idle = double.tryParse(_idle.text.replaceAll(',', '.'));
    final min = int.tryParse(_min.text);
    final max = int.tryParse(_max.text);
    final device = widget.controller.current!;
    final supply = device.supply;
    final budget = unitValue(supply?.power ?? {}, 'input_budget_mw', 1000, 'W');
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
        sectionTitle('灯具功率与亮度', trailing: const DeskBadge('设备端共享配置 · 写入 NVS')),
        const SizedBox(height: 12),
        SectionPair(
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'USB-C 入口整机功率（W）',
                  style: t.type(15, weight: FontWeight.w500),
                ),
                const SizedBox(height: 8),
                const Caption('更换灯具或采样电阻后，按实测功率更新。步进 0.1 W。'),
                if (budget != '—') ...[
                  const SizedBox(height: 4),
                  Caption('按请求电压和可用电流估算，当前可用功率约为 $budget。'),
                ],
                const SizedBox(height: 10),
                input(
                  '满亮输入功率（W）',
                  _full,
                  hint: '24.0',
                  error: _edited && !validFull ? '请输入 0.1–1000 W，保留一位小数' : null,
                ),
                const SizedBox(height: 4),
                const Caption('取 100% 亮度下纯暖、混光、纯冷的最大入口功率。'),
                const SizedBox(height: 8),
                input(
                  '待机输入功率（W）',
                  _idle,
                  hint: '0.8',
                  error: _edited && !validIdle ? '待机功率必须小于满亮功率' : null,
                ),
                const SizedBox(height: 4),
                const Caption('填写关灯时的稳态输入功率。'),
              ],
            ),
          ),
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('亮度范围', style: t.type(15, weight: FontWeight.w500)),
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
                                _edited = true;
                                _result = null;
                              });
                            },
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (isMobileLayout(context) &&
                    MediaQuery.textScalerOf(context).scale(16) > 20) ...[
                  input('最低亮度', _min, suffix: '%'),
                  const SizedBox(height: 8),
                  input('最高亮度', _max, suffix: '%'),
                ] else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: input('最低亮度', _min, suffix: '%')),
                      const SizedBox(width: 8),
                      Expanded(child: input('最高亮度', _max, suffix: '%')),
                    ],
                  ),
                const SizedBox(height: 4),
                if (!validRange)
                  Text(
                    '须满足 1 ≤ 最低亮度 < 最高亮度 ≤ 100。',
                    style: t.type(11, color: t.tone(Tone.error).foreground),
                  )
                else
                  const Caption('网页和拨轮共用，供电不足时会自动限亮。'),
                const SizedBox(height: 8),
                const Notice('保存变更时会先关灯', '功率或范围变更后，可用首页开关或拨轮重新开灯。'),
                const SizedBox(height: 8),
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
                          if (!mounted || widget.controller.current != device) {
                            return;
                          }
                          setState(() {
                            _result = result;
                            if (result != null) _edited = false;
                          });
                        },
                ),
              ],
            ),
          ),
        ),
        if (_result case final result?) ...[
          const SizedBox(height: 8),
          Notice(
            result,
            '',
            tone: result.contains('未确认') ? Tone.warning : Tone.success,
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: DeskButton(
              isMobileLayout(context) ? '返回灯光' : '返回快捷控灯',
              onPressed: widget.onQuick,
            ),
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
      fieldLabel(widget.label),
      TextField(
        controller: widget.controller,
        enabled: widget.enabled,
        readOnly: widget.readOnly,
        obscureText: _hidden,
        autocorrect: false,
        enableSuggestions: false,
        smartDashesType: SmartDashesType.disabled,
        smartQuotesType: SmartQuotesType.disabled,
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
  late DesktopLamp _source;
  final _ssid = TextEditingController();
  final _password = TextEditingController();
  final _admin = TextEditingController();
  final _recoveryPassword = TextEditingController();
  List<Json>? _networks;
  bool _scanning = false;
  String? _result;
  String? _validation;
  bool _maintenance = false;
  bool _rememberAdmin = true;

  @override
  void initState() {
    super.initState();
    _source = widget.controller.current!;
  }

  @override
  void didUpdateWidget(NetworkPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.controller.current!;
    if (_source == next) return;
    if (!_sameLamp(_source, next)) {
      _ssid.clear();
      _password.clear();
      _rememberAdmin = true;
      _maintenance = false;
      _validation = null;
      _networks = null;
    }
    _source = next;
    _scanning = false;
    _result = null;
    _admin.clear();
    _recoveryPassword.clear();
    if (_maintenance) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _maintenance &&
            widget.controller.current == next &&
            widget.controller.adminAvailable &&
            next.maintenance == null) {
          unawaited(widget.controller.loadMaintenance());
        }
      });
    }
  }

  @override
  void dispose() {
    for (final field in [_ssid, _password, _admin, _recoveryPassword]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _scan() async {
    if (_scanning || !widget.controller.canScanWifi) return;
    final target = _source;
    setState(() {
      _scanning = true;
      _networks = null;
    });
    final result = await widget.controller.scanWifi();
    if (!mounted || widget.controller.current != target) return;
    setState(() {
      _scanning = false;
      _networks = result;
    });
  }

  Future<void> _save(bool first) async {
    final target = _source;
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
    if (!mounted || widget.controller.current != target) return;
    if (result != null) {
      _password.clear();
      _admin.clear();
    }
    setState(() => _result = result);
  }

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final device = widget.controller.current!;
    final first = !device.configured;
    final createAdmin =
        first && !device.isBle && device.status['admin_set'] != true;
    final busy = widget.controller.busy;
    final canMaintain =
        widget.controller.adminAvailable && device.requiresLogin;
    final maintenance = _maintenance && canMaintain;
    final currentSsid = device.status['ssid'];
    if (device.setupBlocked) {
      return const Notice(
        '当前无法首次配网',
        '已有蓝牙绑定时，请先用已绑定的 App 创建管理员。新设备请用 SW1 开启配对窗口。',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        sectionTitle(
          maintenance
              ? '离线维护与恢复出厂'
              : first
              ? '首次配网'
              : '更换 Wi-Fi',
          trailing: !canMaintain
              ? device.isBle
                    ? const DeskBadge('蓝牙配网')
                    : const DeskBadge('热点模式 · 192.168.4.1', tone: Tone.warning)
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
        const SizedBox(height: 12),
        if (maintenance)
          _recovery(device)
        else if (!device.wifiAvailable)
          const Notice(
            '局域网已停用',
            '可查看离线维护热点密码。要配置 Wi-Fi，请启用局域网，或用 SW1 开启临时热点后刷新管理状态。',
          )
        else
          SectionPair(
            DeskCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '1. 选择 2.4 GHz Wi-Fi',
                        style: t.type(15, weight: FontWeight.w500),
                      ),
                      DeskButton(
                        _scanning ? '扫描中…' : '扫描网络',
                        quiet: true,
                        accent: true,
                        icon: const Glyph('refresh'),
                        onPressed: widget.controller.canScanWifi ? _scan : null,
                      ),
                    ],
                  ),
                  Caption(
                    device.status['pair_ap'] == true &&
                            device.status['lan_enabled'] == false
                        ? '临时热点已开启。请在窗口内完成配网，成功后将保持启用局域网。'
                        : first && !device.isBle
                        ? '请先连接灯具的 XuanHui-XXXX 热点。'
                        : currentSsid is String && currentSsid.isNotEmpty
                        ? '当前网络  $currentSsid'
                        : '可扫描附近的 Wi-Fi，也可直接输入网络名称。',
                  ),
                  const SizedBox(height: 8),
                  if (_networks?.isEmpty == true)
                    const Caption('未发现网络，可手动输入或重新扫描。'),
                  for (final network in _networks ?? const <Json>[]) ...[
                    InkWell(
                      onTap: busy
                          ? null
                          : () => setState(() {
                              if (_ssid.text != network['ssid']) {
                                _password.clear();
                              }
                              _ssid.text = network['ssid'].toString();
                              _networks = null;
                              _validation = null;
                              _result = null;
                            }),
                      borderRadius: BorderRadius.circular(6),
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: t.box(
                          color: _ssid.text == network['ssid']
                              ? t.accentSoft
                              : t.subtle,
                          stroke: _ssid.text == network['ssid']
                              ? t.accent
                              : t.border,
                          radius: 6,
                        ),
                        child: Row(
                          children: [
                            Glyph(
                              (network['rssi'] as num? ?? -100) > -60
                                  ? 'wifi_strong'
                                  : 'wifi',
                            ),
                            const SizedBox(width: 8),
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
                            const SizedBox(width: 6),
                            Glyph(
                              _ssid.text == network['ssid'] ? 'check' : 'next',
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  fieldLabel('网络名称（SSID，支持手动输入隐藏网络）'),
                  TextField(
                    controller: _ssid,
                    enabled: !busy,
                    autocorrect: false,
                    enableSuggestions: false,
                    smartDashesType: SmartDashesType.disabled,
                    smartQuotesType: SmartQuotesType.disabled,
                    textInputAction: TextInputAction.next,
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
                    createAdmin ? '2. 填写凭证并设置管理密码' : '2. 填写网络凭证',
                    style: t.type(15, weight: FontWeight.w500),
                  ),
                  const SizedBox(height: 8),
                  SecretField(
                    label: 'Wi-Fi 密码',
                    controller: _password,
                    enabled: !busy,
                  ),
                  if (createAdmin) ...[
                    const SizedBox(height: 8),
                    SecretField(
                      label: '设备管理密码（无需用户名）',
                      controller: _admin,
                      enabled: !busy,
                    ),
                    const SizedBox(height: 8),
                    RememberPassword(
                      value: _rememberAdmin,
                      onChanged: busy
                          ? null
                          : (value) => setState(() => _rememberAdmin = value),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Notice(
                    first ? '配网成功后热点自动关闭' : '换网期间局域网连接会短暂中断',
                    device.isBle
                        ? '请保持蓝牙连接，灯具会通过蓝牙返回配网结果。'
                        : '请连接到目标 Wi-Fi，等待应用重新连接灯具。',
                  ),
                  if (_validation case final error?) ...[
                    const SizedBox(height: 6),
                    Text(
                      error,
                      style: t.type(12, color: t.tone(Tone.error).foreground),
                    ),
                  ],
                  const SizedBox(height: 8),
                  DeskButton(
                    busy && !_scanning ? '正在连接…' : '保存并连接 →',
                    primary: true,
                    onPressed: busy ? null : () => _save(createAdmin),
                  ),
                ],
              ),
            ),
          ),
        if (_result case final result?) ...[
          const SizedBox(height: 10),
          Notice('网络连接结果', result),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: DeskButton(
              '刷新连接状态',
              onPressed: busy ? null : widget.onReconnect,
            ),
          ),
        ],
      ],
    );
  }

  Widget _recovery(DesktopLamp device) {
    final data = device.maintenance;
    final physical = device.demo || device.status['pair_mode'] is bool;
    _recoveryPassword.text = data?['password']?.toString() ?? '';
    return SectionPair(
      DeskCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '离线维护热点（WPA2）',
              style: const DeskTokens().type(15, weight: FontWeight.w500),
            ),
            const SizedBox(height: 8),
            Caption(
              physical
                  ? '$blePairingWindowHint 仅在窗口内开放热点，短按 SW1 可退出。'
                  : '旧版固件的维护热点开启条件请参阅对应版本的说明。',
            ),
            const SizedBox(height: 8),
            readout([
              ('热点名称', data?['ssid']?.toString() ?? '—'),
              ('管理地址', 'http://${data?['ip'] ?? '192.168.4.1'}'),
            ]),
            const SizedBox(height: 8),
            SecretField(
              key: ValueKey(device.address),
              label: '热点密码',
              controller: _recoveryPassword,
              readOnly: true,
              enabled: data != null,
            ),
            const SizedBox(height: 8),
            const Notice('离线维护连接指引', '使用热点密码连接 Wi-Fi，打开管理地址，再用原管理密码登录换网。'),
          ],
        ),
      ),
      DeskCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '恢复出厂（实体 SW1）',
              style: const DeskTokens().type(15, weight: FontWeight.w500),
            ),
            const SizedBox(height: 8),
            if (physical)
              readout([
                ('操作前', '先关灯并松开 SW1，退出配对'),
                ('设备空闲时', '重新按住 SW1 至少 10 秒'),
                ('主灯连续闪五次', '松开 SW1，等待重启'),
              ])
            else
              const Caption('请按当前固件版本的说明执行恢复出厂。'),
            const SizedBox(height: 8),
            const Notice(
              '请在正常运行时操作',
              '恢复出厂会清除设备名称、Wi-Fi、密码、功率设置以及蓝牙和 HomeKit 配对。切勿按住 SW1 上电。',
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
  DesktopLamp? _requested;
  late final Timer _poll;

  @override
  void initState() {
    super.initState();
    _readIfNeeded();
    _poll = Timer.periodic(const Duration(seconds: 5), (_) {
      if (ModalRoute.of(context)?.isCurrent != false) {
        unawaited(widget.controller.pollHomeKit());
      }
    });
  }

  @override
  void dispose() {
    _poll.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(HomeKitPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _readIfNeeded();
  }

  void _readIfNeeded() {
    final c = widget.controller;
    final target = c.current;
    if (target == null || !c.adminAvailable || target.homeKit != null) {
      _requested = null;
      return;
    }
    if (_requested == target || c.busy) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          c.current == target &&
          c.adminAvailable &&
          !c.busy &&
          _requested != target &&
          target.homeKit == null) {
        _requested = target;
        unawaited(c.loadHomeKit());
      }
    });
  }

  Future<void> _confirm(String title, String detail, Json change) async {
    final target = widget.controller.current;
    final accepted = await confirmDeviceAction(
      context,
      title: title,
      detail: detail,
      action: '确认并重启',
      destructive: change['unpair'] == true,
    );
    if (accepted && mounted && widget.controller.current == target) {
      await widget.controller.loadHomeKit(change);
    }
  }

  @override
  Widget build(BuildContext context) {
    const t = DeskTokens();
    final device = widget.controller.current;
    final h = device?.homeKit;
    final enabled = h?['enabled'] == true;
    final paired = h?['paired'] == true;
    final name =
        h?['name']?.toString() ??
        device?.status['instance_name']?.toString() ??
        '—';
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
        if (widget.controller.current?.configured == false ||
            widget.controller.current?.status['lan_enabled'] == false)
          const Caption('HomeKit 需要先启用局域网并将灯具接入 Wi-Fi。'),
        const SizedBox(height: 12),
        SectionPair(
          DeskCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                sectionTitle(
                  '服务状态与配件名称',
                  trailing: DeskButton(
                    '刷新状态',
                    quiet: true,
                    accent: true,
                    height: 36,
                    onPressed: busy
                        ? null
                        : () => widget.controller.loadHomeKit(),
                  ),
                ),
                const SizedBox(height: 8),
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
                readout([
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
                const SizedBox(height: 8),
                if (device?.syncsNames == true)
                  const Caption('配件名随设备名称更新。Apple「家庭」中自定的名称可能与此处不同。')
                else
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
                const SizedBox(height: 8),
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
                sectionTitle('配对码与二维码', trailing: const DeskBadge('仅在线且未配对可见')),
                const SizedBox(height: 8),
                if (visible && code.isNotEmpty) ...[
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        code,
                        style: t.type(16, mono: true, weight: FontWeight.w700),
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
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Center(
                        child: CustomPaint(
                          size: Size.square(
                            isMobileLayout(context) ? 184 : 128,
                          ),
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
