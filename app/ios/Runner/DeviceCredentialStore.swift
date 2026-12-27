import Flutter
import Security

enum DeviceCredentialStore {
  static func perform(_ call: FlutterMethodCall) -> Any? {
    guard let args = call.arguments as? [String: Any],
          let account = args["key"] as? String, !account.isEmpty else {
      return FlutterError(code: "invalid_args", message: "Missing credential key", details: nil)
    }
    var query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: "top.hylcreative.xuanhui.device-credentials",
      kSecAttrAccount: account,
    ]
    var status: OSStatus
    switch call.method {
    case "read":
      query[kSecReturnData] = true
      query[kSecMatchLimit] = kSecMatchLimitOne
      var item: CFTypeRef?
      status = SecItemCopyMatching(query as CFDictionary, &item)
      if status == errSecItemNotFound { return nil }
      if status == errSecSuccess, let data = item as? Data {
        return String(data: data, encoding: .utf8)
      }
    case "write":
      guard let value = args["value"] as? String else {
        return FlutterError(code: "invalid_args", message: "Missing credential value", details: nil)
      }
      let attributes: [CFString: Any] = [
        kSecValueData: Data(value.utf8),
        kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      ]
      status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
      if status == errSecItemNotFound {
        query.merge(attributes) { _, new in new }
        status = SecItemAdd(query as CFDictionary, nil)
      }
    case "delete":
      status = SecItemDelete(query as CFDictionary)
      if status == errSecItemNotFound { return nil }
    default:
      return FlutterMethodNotImplemented
    }
    guard status != errSecSuccess else { return nil }
    return FlutterError(code: "keychain_\(call.method)_failed", message: "OSStatus \(status)", details: nil)
  }
}
