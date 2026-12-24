import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate, NSPopoverDelegate, NSWindowDelegate {
  private let popover = NSPopover()
  private var statusItem: NSStatusItem?
  private var panelChannel: FlutterMethodChannel?
  private var controller: FlutterViewController?
  private var quickHeight: CGFloat = 246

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
    popover.contentViewController = viewController
    popover.contentSize = NSSize(width: 360, height: quickHeight)
    popover.behavior = .transient
    popover.animates = false
    popover.delegate = self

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
        if self.popover.isShown {
          self.panelChannel?.invokeMethod("shown", arguments: nil)
        } else {
          self.showPanel()
        }
      case "hide":
        self.popover.performClose(nil)
      case "setHeight":
        if let height = call.arguments as? Int {
          self.quickHeight = CGFloat(min(max(height, 172), 530))
          self.updatePopoverSize()
        }
      case "showManagement":
        self.showManagement()
      case "showQuick":
        self.showPanel()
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

  private func updatePopoverSize() {
    let available = (statusItem?.button?.window?.screen?.visibleFrame.height ?? 600) - 20
    popover.contentSize = NSSize(width: 360, height: min(quickHeight, available))
  }

  @objc private func statusClick(_ sender: NSStatusBarButton) {
    if NSApp.currentEvent?.type == .rightMouseUp {
      let menu = NSMenu()
      menu.addItem(withTitle: "设备管理", action: #selector(openManagement), keyEquivalent: "").target = self
      menu.addItem(withTitle: "本机连接偏好", action: #selector(showSettings), keyEquivalent: "").target = self
      menu.addItem(.separator())
      menu.addItem(withTitle: "退出玄晖", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    } else if popover.isShown {
      popover.performClose(nil)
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
    guard !popover.isShown, let button = statusItem?.button, let controller = controller else { return }
    if manager.contentViewController === controller {
      manager.orderOut(nil)
      manager.contentViewController = nil
    }
    if popover.contentViewController !== controller {
      popover.contentViewController = controller
    }
    updatePopoverSize()
    activate()
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    controller.view.window?.makeKey()
  }

  private func showManagement() {
    guard let controller = controller else { return }
    if popover.isShown { popover.close() }
    if popover.contentViewController === controller {
      popover.contentViewController = nil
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
    manager.orderOut(nil)
    panelChannel?.invokeMethod("hidden", arguments: nil)
    panelChannel?.invokeMethod("openQuick", arguments: nil)
    return false
  }

  func popoverDidShow(_ notification: Notification) {
    panelChannel?.invokeMethod("shown", arguments: nil)
  }

  func popoverDidClose(_ notification: Notification) {
    panelChannel?.invokeMethod("hidden", arguments: nil)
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
