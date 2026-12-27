import 'dart:async';
import 'dart:io';

// Keep compatibility with Flutter releases bundling Material.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'credential_store.dart';
import 'design.dart';
import 'desktop_controls.dart';
import 'lamp_connection.dart';
import 'lamp_controller.dart';
import 'management.dart';
import 'mobile.dart';
import 'native_panel.dart';

export 'native_panel.dart' show desktopChannel;

const _preferencesKey = 'quick_panel.preferences';
bool get _mobile => Platform.isAndroid || Platform.isIOS;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final storage = SharedPreferencesAsync();
  String? value;
  try {
    value = await storage.getString(_preferencesKey);
  } on PlatformException {
    // First launch can still use the demo if platform storage is unavailable.
  }
  runApp(
    XuanHuiApp(
      controller: LampController(
        value == null && _mobile
            ? const PanelPreferences(demo: false)
            : PanelPreferences.decode(value),
        savePreferences: (p) => storage.setString(_preferencesKey, p.encode()),
        credentialStore: const DesktopCredentialStore(),
      ),
    ),
  );
}

class XuanHuiApp extends StatelessWidget {
  const XuanHuiApp({
    super.key,
    required this.controller,
    this.useDesktopHost = true,
  });
  final LampController controller;
  final bool useDesktopHost;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '玄晖控制台',
    debugShowCheckedModeBanner: false,
    theme: _mobile
        ? const DeskTokens().mobileTheme()
        : const DeskTokens().theme(),
    localizationsDelegates: _mobile
        // ignore: deprecated_member_use
        ? GlobalMaterialLocalizations.delegates
        : null,
    supportedLocales: _mobile
        ? const [Locale('zh', 'CN')]
        : const [Locale('en', 'US')],
    home: _mobile
        ? MobileConsole(controller)
        : _Desktop(controller: controller, useDesktopHost: useDesktopHost),
  );
}

class _Desktop extends StatefulWidget {
  const _Desktop({required this.controller, required this.useDesktopHost});
  final LampController controller;
  final bool useDesktopHost;
  @override
  State<_Desktop> createState() => _DesktopState();
}

class _DesktopState extends State<_Desktop> {
  final _managementKey = GlobalKey<ManagementWindowState>();
  bool _management = false;
  bool _preferences = false;
  DevicePage _initialPage = DevicePage.overview;

  @override
  void initState() {
    super.initState();
    if (widget.useDesktopHost) {
      desktopChannel.setMethodCallHandler(_fromHost);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _host('ready');
      });
    } else {
      widget.controller.setVisible(true);
    }
  }

  Future<void> _fromHost(MethodCall call) async {
    if (!mounted) return;
    switch (call.method) {
      case 'networkChanged':
        widget.controller.onNetworkChanged();
      case 'shown':
        widget.controller.setVisible(true);
      case 'hidden':
        widget.controller.setVisible(false);
      case 'openSettings':
        _dismissRootRoutes();
        if (_management) _host('showQuick');
        setState(() {
          _management = false;
          _preferences = true;
        });
      case 'openManagementSettings':
        _openManagementSettings();
      case 'openManagement':
        _openManagement();
      case 'openQuick':
        _dismissRootRoutes();
        setState(() {
          _management = false;
          _preferences = false;
        });
    }
  }

  void _host(String method, [Object? value]) {
    if (widget.useDesktopHost) {
      unawaited(desktopChannel.invokeMethod<void>(method, value));
    }
  }

  void _dismissRootRoutes() {
    final navigator = Navigator.maybeOf(context, rootNavigator: true);
    if (navigator != null && navigator.canPop()) {
      navigator.popUntil((route) => route.isFirst);
    }
  }

  void _openManagement() {
    if (_management) {
      _host('showManagement');
      return;
    }
    setState(() {
      _initialPage = widget.controller.current?.powerUnset == true
          ? DevicePage.settings
          : DevicePage.overview;
      _management = true;
    });
    _host('showManagement');
    unawaited(widget.controller.refresh(details: true));
  }

  void _openManagementSettings() {
    _dismissRootRoutes();
    final management = _managementKey.currentState;
    if (_management && management != null) {
      management.openPreferences();
    } else {
      setState(() {
        _initialPage = DevicePage.preferences;
        _management = true;
      });
    }
    _host('showManagement');
  }

  void _openQuick() {
    _dismissRootRoutes();
    setState(() {
      _management = false;
      _preferences = false;
    });
    _host('showQuick');
  }

  void _escapeQuick() {
    if (_preferences) {
      setState(() => _preferences = false);
    } else {
      _host('hide');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: _management
        ? ManagementWindow(
            key: _managementKey,
            controller: widget.controller,
            initialPage: _initialPage,
            onQuick: _openQuick,
            windowAction: (action) => _host('windowAction', action),
          )
        : CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): _escapeQuick,
            },
            child: Focus(
              autofocus: true,
              child: ListenableBuilder(
                listenable: widget.controller,
                builder: (context, _) => QuickPanel(
                  controller: widget.controller,
                  onManage: _openManagement,
                  showPreferences: _preferences,
                  onPreferences: (value) =>
                      setState(() => _preferences = value),
                  onResize: (height) => _host('setHeight', height),
                ),
              ),
            ),
          ),
  );

  @override
  void dispose() {
    if (widget.useDesktopHost) desktopChannel.setMethodCallHandler(null);
    widget.controller.dispose();
    super.dispose();
  }
}
