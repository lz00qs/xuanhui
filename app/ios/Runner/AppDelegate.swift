import Flutter
import Network
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  // A phone may keep its cellular default route while joining a lamp's Wi-Fi.
  private let wifi = NWPathMonitor(requiredInterfaceType: .wifi)

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    let panel = FlutterMethodChannel(
      name: "top.hylcreative.xuanhui/panel", binaryMessenger: messenger
    )
    panel.setMethodCallHandler { call, result in
      switch call.method {
      case "clientName":
        // The OS may supply a generic model name for privacy.
        result(UIDevice.current.name)
      case "discoverLan":
        BonjourLanDiscovery().start(result)
      case "keepScreenOn":
        guard let enabled = call.arguments as? Bool else {
          result(FlutterError(code: "invalid_args", message: "Expected a boolean", details: nil))
          return
        }
        UIApplication.shared.isIdleTimerDisabled = enabled
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    wifi.pathUpdateHandler = { path in
      if path.status == .satisfied {
        panel.invokeMethod("networkChanged", arguments: nil)
      }
    }
    wifi.start(queue: .main)

    // Use a serial background task queue so keychain I/O never blocks rendering.
    let credentials = FlutterMethodChannel(
      name: "top.hylcreative.xuanhui/credentials", binaryMessenger: messenger,
      codec: FlutterStandardMethodCodec.sharedInstance(),
      taskQueue: messenger.makeBackgroundTaskQueue?()
    )
    credentials.setMethodCallHandler { call, result in
      result(DeviceCredentialStore.perform(call))
    }
  }
}
