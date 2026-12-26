// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'design.dart';
import 'lamp_connection.dart';
import 'lamp_controller.dart';

/// Adds the missing connection to this computer, separately from opening
/// the lamp's pairing window for other phones and computers.
class QuickPairRow extends StatelessWidget {
  const QuickPairRow(
    this.controller, {
    super.key,
    required this.hint,
    required this.onPair,
    this.repair = false,
  });

  final LampController controller;
  final String hint;
  final bool repair;
  final VoidCallback? onPair;

  Future<void> _start(BuildContext context, DesktopLamp source) async {
    final mode = controller.preferences.mode;
    if (mode != LinkMode.automatic) {
      final confirmed = await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (ctx) => AlertDialog(
          title: const Text('切换到自动模式？'),
          content: Text(
            '本机当前使用「${mode.label}」。切换后可添加另一种连接，优先使用 LAN，局域网不可用时使用蓝牙。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            DeskButton(
              '切换并继续',
              primary: true,
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      );
      if (confirmed != true ||
          !context.mounted ||
          !controller.canPairOtherRoute(source)) {
        return;
      }
      if (!await controller.updatePreferences(LinkMode.automatic, false)) {
        return;
      }
    }
    if (context.mounted &&
        controller.canPairOtherRoute(source) &&
        !controller.busy) {
      onPair?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final source = controller.current!;
    final lan = source.isBle;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                lan
                    ? '本机局域网连接'
                    : repair
                    ? '本机蓝牙配对已失效'
                    : '本机蓝牙连接',
                style: const DeskTokens().type(15, weight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Caption(hint),
            ],
          ),
        ),
        const SizedBox(width: 12),
        DeskButton(
          lan
              ? '快速配对 LAN'
              : repair
              ? '重新配对'
              : '快速配对蓝牙',
          primary: true,
          icon: Icon(
            lan ? Icons.lan_outlined : Icons.bluetooth_connected_rounded,
            size: 16,
          ),
          onPressed: onPair == null || controller.busy
              ? null
              : () => _start(context, source),
        ),
      ],
    );
  }
}
