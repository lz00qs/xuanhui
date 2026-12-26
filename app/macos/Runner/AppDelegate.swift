import Cocoa
import FlutterMacOS
import Network
import Security

@main
class AppDelegate: FlutterAppDelegate, NSWindowDelegate {
  // Match the Flutter canvas while either window is attaching the Flutter view.
  private static let canvasColor = NSColor(srgbRed: 22 / 255, green: 24 / 255, blue: 29 / 255, alpha: 1)
  private let quickWidth: CGFloat = 320
  private var statusItem: NSStatusItem?
  private var panelChannel: FlutterMethodChannel?
  private var credentialsChannel: FlutterMethodChannel?
  private let credentialStore = DeviceCredentialStore()
  private var controller: FlutterViewController?
  private var quickHeight: CGFloat = 232
  private var panelResizeScheduled = false
  private var outsideClickMonitor: Any?
  private var activeDiscoveries: [BonjourLanDiscovery] = []
  private var networkMonitors: [NWPathMonitor] = []
  private var networkChange: DispatchWorkItem?

  private lazy var quickPanel: NSPanel = {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: quickWidth, height: quickHeight),
      styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.title = "玄晖快捷控灯"
    panel.appearance = NSAppearance(named: .darkAqua)
    panel.backgroundColor = AppDelegate.canvasColor
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.level = .floating
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.isMovable = false
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.delegate = self
    installFlutterHost(in: panel)
    return panel
  }()

  private lazy var manager: ManagementNSWindow = {
    let window = ManagementNSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = "玄晖控制台"
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = AppDelegate.canvasColor
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    let toolbar = NSToolbar(identifier: "ManagementToolbar")
    toolbar.displayMode = .iconOnly
    toolbar.allowsUserCustomization = false
    toolbar.autosavesConfiguration = false
    window.toolbar = toolbar
    window.toolbarStyle = .unifiedCompact
    window.titlebarSeparatorStyle = .none
    window.isMovableByWindowBackground = false
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: 680, height: 440)
    window.delegate = self
    installFlutterHost(in: window)
    window.center()
    return window
  }()

  override func applicationDidFinishLaunching(_ notification: Notification) {
    let viewController = FlutterViewController()
    RegisterGeneratedPlugins(registry: viewController)
    controller = viewController

    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    statusItem = item
    let symbol = NSImage(named: "XuanHuiMenu")
    symbol?.accessibilityDescription = "玄晖"
    symbol?.isTemplate = true
    item.button?.image = symbol
    item.button?.toolTip = "玄晖"
    item.button?.target = self
    item.button?.action = #selector(statusClick(_:))
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

    let channel = FlutterMethodChannel(
      name: "top.hylcreative.xuanhui/panel", binaryMessenger: viewController.engine.binaryMessenger
    )
    panelChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(FlutterMethodNotImplemented); return }
      // Flutter waits synchronously for a new frame during resize. Defer handoffs
      // and measured panel resizes out of the Flutter method callback's run loop.
      switch call.method {
      case "ready":
        DispatchQueue.main.async { [weak self] in
          guard let self = self else { return }
          if self.quickPanel.isVisible {
            self.panelChannel?.invokeMethod("shown", arguments: nil)
          } else {
            self.showPanel()
          }
        }
      case "hide":
        DispatchQueue.main.async { [weak self] in self?.hidePanel() }
      case "setHeight":
        if let height = call.arguments as? Int {
          self.setPanelHeight(height)
        }
      case "showManagement":
        DispatchQueue.main.async { [weak self] in self?.showManagement() }
      case "showQuick":
        DispatchQueue.main.async { [weak self] in self?.showPanel() }
      case "clientName":
        DispatchQueue.global(qos: .utility).async {
          let name = Host.current().localizedName
          DispatchQueue.main.async { result(name) }
        }
        return
      case "discoverLan":
        let discovery = BonjourLanDiscovery()
        self.activeDiscoveries.append(discovery)
        discovery.start { [weak self, weak discovery] services, error in
          if let discovery = discovery {
            self?.activeDiscoveries.removeAll { $0 === discovery }
          }
          if let error = error {
            result(FlutterError(code: "mdns_failed", message: error, details: nil))
          } else {
            result(services)
          }
        }
        return
      case "windowAction":
        switch call.arguments as? String {
        case "close": self.manager.performClose(nil)
        case "minimize": self.manager.miniaturize(nil)
        case "maximize": self.manager.zoom(nil)
        case "drag":
          if let event = self.manager.consumeDragEvent() {
            self.manager.performDrag(with: event)
            if let up = NSEvent.mouseEvent(
              with: .leftMouseUp,
              location: self.manager.mouseLocationOutsideOfEventStream,
              modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: self.manager.windowNumber,
              context: nil,
              eventNumber: 0,
              clickCount: 1,
              pressure: 0
            ) {
              self.controller?.view.mouseUp(with: up)
            }
          }
        default: break
        }
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      result(nil)
    }

    let credChannel = FlutterMethodChannel(
      name: "top.hylcreative.xuanhui/credentials", binaryMessenger: viewController.engine.binaryMessenger
    )
    credentialsChannel = credChannel
    credChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(FlutterMethodNotImplemented); return }
      let args = call.arguments as? [String: Any]
      guard let key = args?["key"] as? String, !key.isEmpty else {
        result(FlutterError(code: "invalid_args", message: "Missing credential key", details: nil))
        return
      }
      switch call.method {
      case "read":
        self.credentialStore.read(account: key) { value, status in
          if status == errSecSuccess {
            result(value)
          } else {
            result(FlutterError(code: "keychain_read_failed", message: "OSStatus \(status)", details: nil))
          }
        }
      case "write":
        guard let value = args?["value"] as? String else {
          result(FlutterError(code: "invalid_args", message: "Missing credential value", details: nil))
          return
        }
        self.credentialStore.write(account: key, value: value) { status in
          if status == errSecSuccess {
            result(nil)
          } else {
            result(FlutterError(code: "keychain_write_failed", message: "OSStatus \(status)", details: nil))
          }
        }
      case "delete":
        self.credentialStore.delete(account: key) { status in
          if status == errSecSuccess {
            result(nil)
          } else {
            result(FlutterError(code: "keychain_delete_failed", message: "OSStatus \(status)", details: nil))
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    watchNetworks()
    DispatchQueue.main.async { [weak self] in self?.showPanel() }
  }

  private func watchNetworks() {
    // Local Wi-Fi may return while Ethernet remains the default route.
    networkMonitors = [NWPathMonitor(), NWPathMonitor(requiredInterfaceType: .wifi)]
    for monitor in networkMonitors {
      monitor.pathUpdateHandler = { [weak self] path in
        guard path.status == .satisfied else { return }
        DispatchQueue.main.async { [weak self] in self?.scheduleNetworkChange() }
      }
      monitor.start(queue: .main)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(stopWatchingNetworks(_:)),
      name: NSApplication.willTerminateNotification, object: nil
    )
  }

  private func scheduleNetworkChange() {
    guard !networkMonitors.isEmpty else { return }
    networkChange?.cancel()
    let change = DispatchWorkItem { [weak self] in
      self?.panelChannel?.invokeMethod("networkChanged", arguments: nil)
    }
    networkChange = change
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500), execute: change)
  }

  @objc private func stopWatchingNetworks(_ notification: Notification) {
    NotificationCenter.default.removeObserver(self, name: NSApplication.willTerminateNotification, object: nil)
    for monitor in networkMonitors {
      monitor.pathUpdateHandler = nil
      monitor.cancel()
    }
    networkMonitors.removeAll()
    networkChange?.cancel()
    networkChange = nil
  }

  private func setPanelHeight(_ height: Int) {
    let clamped = CGFloat(min(max(height, 140), 460))
    guard clamped != quickHeight else { return }
    quickHeight = clamped
    guard !panelResizeScheduled else { return }
    panelResizeScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.panelResizeScheduled = false
      guard self.quickPanel.isVisible,
            self.controller?.parent === self.quickPanel.contentViewController else { return }
      self.positionPanel()
    }
  }

  private func positionPanel() {
    let button = statusItem?.button
    let window = button?.window
    guard let screen = window?.screen ?? NSScreen.main else { return }
    let area = screen.visibleFrame.insetBy(dx: 6, dy: 6)
    let width = min(quickWidth, area.width)
    let height = min(quickHeight, area.height)
    let anchorX = if let button = button, let window = window {
      window.convertToScreen(button.convert(button.bounds, to: nil)).midX
    } else {
      area.maxX
    }
    let left = min(max(anchorX - width / 2, area.minX), area.maxX - width)
    let frame = NSRect(x: left, y: area.maxY - height, width: width, height: height)
    if quickPanel.frame != frame { quickPanel.setFrame(frame, display: true) }
  }

  @objc private func statusClick(_ sender: NSStatusBarButton) {
    if NSApp.currentEvent?.type == .rightMouseUp {
      let menu = NSMenu()
      menu.addItem(withTitle: "设备管理", action: #selector(openManagement), keyEquivalent: "").target = self
      menu.addItem(withTitle: "本机连接偏好", action: #selector(showSettings), keyEquivalent: "").target = self
      menu.addItem(.separator())
      menu.addItem(withTitle: "退出玄晖", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    } else if quickPanel.isVisible {
      hidePanel()
    } else {
      panelChannel?.invokeMethod("openQuick", arguments: nil)
      showPanel()
    }
  }

  private func activate() {
    if #available(macOS 14.0, *) {
      NSApp.activate()
    } else {
      NSApp.activate(ignoringOtherApps: true)
    }
  }

  private func installFlutterHost(in window: NSWindow) {
    // Keep each window's frame independent of the shared Flutter view's last size.
    let host = NSViewController()
    host.view = NSView(frame: window.contentView?.bounds ?? .zero)
    window.contentViewController = host
  }

  /// Returns true when the window becomes visible or receives the shared view.
  private func showFlutterContent(in window: NSWindow, controller: FlutterViewController) -> Bool {
    guard let host = window.contentViewController else { return false }
    let wasVisible = window.isVisible && !window.isMiniaturized
    if window.isMiniaturized { window.deminiaturize(nil) }
    if !window.isVisible { window.orderFrontRegardless() }
    guard controller.parent !== host else { return !wasVisible }

    // Resize only after the view belongs to the visible destination (and its display).
    let previousWindow = controller.parent?.view.window
    let view = controller.view
    view.removeFromSuperview()
    controller.removeFromParent()
    host.addChild(controller)
    host.view.addSubview(view)
    view.frame = host.view.bounds
    view.autoresizingMask = [.width, .height]
    previousWindow?.orderOut(nil)
    return true
  }

  private func showPanel() {
    guard let controller = controller else { return }
    let ownsController = controller.parent === quickPanel.contentViewController
    if !ownsController { positionPanel() }
    let didShow = showFlutterContent(in: quickPanel, controller: controller)
    if ownsController { positionPanel() }
    if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
    quickPanel.makeKeyAndOrderFront(nil)
    if didShow { quickPanel.makeFirstResponder(controller.view) }
    if outsideClickMonitor == nil {
      outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
        guard let self = self, !self.quickPanel.frame.contains(NSEvent.mouseLocation) else { return }
        if let button = self.statusItem?.button, let window = button.window,
           window.convertToScreen(button.convert(button.bounds, to: nil)).contains(NSEvent.mouseLocation) {
          return
        }
        self.hidePanel()
      }
    }
    if didShow { panelChannel?.invokeMethod("shown", arguments: nil) }
  }

  private func stopMonitoringOutsideClicks() {
    if let outsideClickMonitor = outsideClickMonitor {
      NSEvent.removeMonitor(outsideClickMonitor)
      self.outsideClickMonitor = nil
    }
  }

  private func hidePanel() {
    stopMonitoringOutsideClicks()
    guard quickPanel.isVisible else { return }
    quickPanel.orderOut(nil)
    panelChannel?.invokeMethod("hidden", arguments: nil)
  }

  private func showManagement() {
    guard let controller = controller else { return }
    // Only the management window needs the standard macOS application menu.
    if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    let didShow = showFlutterContent(in: manager, controller: controller)
    stopMonitoringOutsideClicks()
    activate()
    manager.makeKeyAndOrderFront(nil)
    if didShow {
      manager.makeFirstResponder(controller.view)
      panelChannel?.invokeMethod("shown", arguments: nil)
    }
  }

  @objc private func openManagement() {
    panelChannel?.invokeMethod("openManagement", arguments: nil)
  }

  @objc private func showSettings() {
    panelChannel?.invokeMethod("openSettings", arguments: nil)
    showPanel()
  }

  @IBAction private func openAppSettings(_ sender: NSMenuItem) {
    panelChannel?.invokeMethod("openManagementSettings", arguments: nil)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if sender === quickPanel {
      hidePanel()
      return false
    }
    manager.orderOut(nil)
    NSApp.setActivationPolicy(.accessory)
    panelChannel?.invokeMethod("hidden", arguments: nil)
    panelChannel?.invokeMethod("openQuick", arguments: nil)
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if manager.isMiniaturized, controller?.parent === manager.contentViewController {
      showManagement()
    } else if !manager.isVisible {
      panelChannel?.invokeMethod("openQuick", arguments: nil)
      showPanel()
    }
    return false
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}

private final class ManagementNSWindow: NSWindow {
  private var activeLeftMouseDown: NSEvent?

  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown:
      activeLeftMouseDown = event
    case .leftMouseUp:
      activeLeftMouseDown = nil
    default:
      break
    }
    super.sendEvent(event)
  }

  func consumeDragEvent() -> NSEvent? {
    let event = activeLeftMouseDown
    activeLeftMouseDown = nil
    return event
  }
}

private final class BonjourLanDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
  private let browser = NetServiceBrowser()
  private var pending: [NetService] = []
  private var found: [String: [String: Any]] = [:]
  private var completion: (([[String: Any]], String?) -> Void)?
  private var timer: DispatchWorkItem?

  func start(completion: @escaping ([[String: Any]], String?) -> Void) {
    self.completion = completion
    browser.delegate = self
    let finishTask = DispatchWorkItem { [weak self] in
      self?.finish(error: nil)
    }
    timer = finishTask
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: finishTask)
    browser.searchForServices(ofType: "_http._tcp.", inDomain: "local.")
  }

  private func finish(error: String?) {
    guard let done = completion else { return }
    completion = nil
    timer?.cancel()
    timer = nil
    browser.stop()
    browser.delegate = nil
    for service in pending {
      service.stop()
      service.delegate = nil
    }
    pending.removeAll()
    let items = Array(found.values)
    done(items, error)
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
    service.delegate = self
    pending.append(service)
    service.resolve(withTimeout: 1.5)
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
    let code = errorDict[NetService.errorCode]?.intValue ?? -1
    finish(error: "Bonjour scan failed (\(code))")
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    guard let rawHost = sender.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")) else {
      return
    }
    let host = rawHost.lowercased()
    let port = sender.port > 0 ? sender.port : 80
    let key = "\(host):\(port)"
    found[key] = [
      "name": sender.name,
      "host": host,
      "port": port,
    ]
  }
}

private final class DeviceCredentialStore {
  private let service = "top.hylcreative.xuanhui.device-credentials"
  private let queue = DispatchQueue(label: "top.hylcreative.xuanhui.credentials", qos: .userInitiated)

  func read(account: String, completion: @escaping (String?, OSStatus) -> Void) {
    queue.async { [service] in
      let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: service,
        kSecAttrAccount: account,
        kSecReturnData: true,
        kSecMatchLimit: kSecMatchLimitOne,
      ]
      var item: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &item)
      let resultValue: String?
      let finalStatus: OSStatus
      if status == errSecItemNotFound {
        resultValue = nil
        finalStatus = errSecSuccess
      } else if status == errSecSuccess, let data = item as? Data {
        resultValue = String(data: data, encoding: .utf8)
        finalStatus = errSecSuccess
      } else {
        resultValue = nil
        finalStatus = status
      }
      DispatchQueue.main.async { completion(resultValue, finalStatus) }
    }
  }

  func write(account: String, value: String, completion: @escaping (OSStatus) -> Void) {
    queue.async { [service] in
      guard let data = value.data(using: .utf8) else {
        DispatchQueue.main.async { completion(errSecParam) }
        return
      }
      let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: service,
        kSecAttrAccount: account,
      ]
      let update: [CFString: Any] = [
        kSecValueData: data,
        kSecAttrLabel: "XuanHui \(account)",
      ]
      var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
      if status != errSecSuccess {
        if status != errSecItemNotFound {
          SecItemDelete(query as CFDictionary)
        }
        var addQuery = query
        addQuery[kSecValueData] = data
        addQuery[kSecAttrLabel] = "XuanHui \(account)"
        status = SecItemAdd(addQuery as CFDictionary, nil)
      }
      DispatchQueue.main.async { completion(status) }
    }
  }

  func delete(account: String, completion: @escaping (OSStatus) -> Void) {
    queue.async { [service] in
      let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: service,
        kSecAttrAccount: account,
      ]
      let status = SecItemDelete(query as CFDictionary)
      let finalStatus = (status == errSecSuccess || status == errSecItemNotFound) ? errSecSuccess : status
      DispatchQueue.main.async { completion(finalStatus) }
    }
  }
}
