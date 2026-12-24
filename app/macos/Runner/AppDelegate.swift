import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate, NSWindowDelegate {
  private let quickWidth: CGFloat = 360
  private var statusItem: NSStatusItem?
  private var panelChannel: FlutterMethodChannel?
  private var controller: FlutterViewController?
  private var quickHeight: CGFloat = 238
  private var outsideClickMonitor: Any?
  private var activeDiscoveries: [BonjourLanDiscovery] = []

  private lazy var quickPanel: NSPanel = {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: quickWidth, height: quickHeight),
      styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.title = "玄晖快捷控灯"
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.level = .floating
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.isMovable = false
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.delegate = self
    return panel
  }()

  private lazy var manager: NSWindow = {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = "玄晖控制台"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isMovableByWindowBackground = true
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: 760, height: 480)
    window.delegate = self
    window.center()
    return window
  }()

  override func applicationDidFinishLaunching(_ notification: Notification) {
    let viewController = FlutterViewController()
    RegisterGeneratedPlugins(registry: viewController)
    controller = viewController

    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    statusItem = item
    let symbol = NSImage(systemSymbolName: "lightbulb", accessibilityDescription: "玄晖")
    symbol?.isTemplate = true
    item.button?.image = symbol
    item.button?.toolTip = "玄晖"
    item.button?.target = self
    item.button?.action = #selector(statusClick(_:))
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

    let channel = FlutterMethodChannel(
      name: "com.xuanhui.app/panel", binaryMessenger: viewController.engine.binaryMessenger
    )
    panelChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(FlutterMethodNotImplemented); return }
      switch call.method {
      case "ready":
        if self.quickPanel.isVisible {
          self.panelChannel?.invokeMethod("shown", arguments: nil)
        } else {
          self.showPanel()
        }
      case "hide":
        self.hidePanel()
      case "setHeight":
        if let height = call.arguments as? Int {
          self.quickHeight = CGFloat(min(max(height, 172), 530))
          if self.quickPanel.isVisible {
            self.positionPanel()
          }
        }
      case "showManagement":
        self.showManagement()
      case "showQuick":
        self.showPanel()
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
        default: break
        }
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      result(nil)
    }
    DispatchQueue.main.async { [weak self] in self?.showPanel() }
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
    quickPanel.setFrame(NSRect(x: left, y: area.maxY - height, width: width, height: height), display: true)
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

  private func showPanel() {
    guard let controller = controller else { return }
    if manager.contentViewController === controller {
      manager.orderOut(nil)
      manager.contentViewController = nil
    }
    if quickPanel.contentViewController !== controller {
      quickPanel.contentViewController = controller
    }
    positionPanel()
    quickPanel.makeKeyAndOrderFront(nil)
    quickPanel.makeFirstResponder(controller.view)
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
    panelChannel?.invokeMethod("shown", arguments: nil)
  }

  private func hidePanel() {
    if let outsideClickMonitor = outsideClickMonitor {
      NSEvent.removeMonitor(outsideClickMonitor)
      self.outsideClickMonitor = nil
    }
    guard quickPanel.isVisible else { return }
    quickPanel.orderOut(nil)
    panelChannel?.invokeMethod("hidden", arguments: nil)
  }

  private func showManagement() {
    guard let controller = controller else { return }
    hidePanel()
    if quickPanel.contentViewController === controller {
      quickPanel.contentViewController = nil
    }
    if manager.contentViewController !== controller {
      manager.contentViewController = controller
    }
    if manager.isMiniaturized { manager.deminiaturize(nil) }
    activate()
    manager.makeKeyAndOrderFront(nil)
    panelChannel?.invokeMethod("shown", arguments: nil)
  }

  @objc private func openManagement() {
    panelChannel?.invokeMethod("openManagement", arguments: nil)
  }

  @objc private func showSettings() {
    showPanel()
    panelChannel?.invokeMethod("openSettings", arguments: nil)
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if sender === quickPanel {
      hidePanel()
      return false
    }
    manager.orderOut(nil)
    panelChannel?.invokeMethod("hidden", arguments: nil)
    panelChannel?.invokeMethod("openQuick", arguments: nil)
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !manager.isVisible { showPanel() }
    return false
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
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
