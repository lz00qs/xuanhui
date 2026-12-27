import Flutter
import Network

/// Resolve SRV host names for the shared Dart identity checks, without opening
/// HTTP connections to unrelated Bonjour services on the local network.
final class BonjourLanDiscovery: NSObject, NetServiceDelegate {
  private let browser = NWBrowser(for: .bonjour(type: "_http._tcp", domain: "local."), using: .tcp)
  private var services = [NWEndpoint: NetService]()

  func start(_ reply: @escaping FlutterResult) {
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      guard let self else { return }
      let endpoints = Set(results.map(\.endpoint))
      for endpoint in self.services.keys where !endpoints.contains(endpoint) {
        self.services.removeValue(forKey: endpoint)?.stop()
      }
      for endpoint in endpoints where self.services[endpoint] == nil {
        guard case .service(let name, let type, let domain, _) = endpoint else { continue }
        let service = NetService(domain: domain, type: type, name: name)
        self.services[endpoint] = service
        service.delegate = self
        service.resolve(withTimeout: 2)
      }
    }
    browser.start(queue: .main)
    // An initial .waiting(.dns(...)) can mean the permission prompt is still
    // visible. Keep the browser alive to let it resume if the user accepts.
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
      reply(self.finish())
    }
  }

  private func finish() -> Any {
    defer {
      browser.cancel()
      for service in services.values {
        service.delegate = nil
        service.stop()
      }
    }

    let denied = DNSServiceErrorType(kDNSServiceErr_PolicyDenied)
    switch browser.state {
    case .waiting(.dns(denied)), .failed(.dns(denied)):
      return FlutterError(
        code: "local_network_denied",
        message: "请在系统设置中允许「玄晖控制台」访问本地网络，再重新扫描。", details: nil
      )
    case .failed(let error):
      return FlutterError(code: "mdns_failed", message: error.localizedDescription, details: nil)
    default:
      return services.values.compactMap { service -> [String: Any]? in
        guard let host = service.hostName, service.port > 0 else { return nil }
        return ["name": service.name, "host": host, "port": service.port]
      }
    }
  }
}
