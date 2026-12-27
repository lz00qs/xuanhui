import Flutter
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import Runner

struct RunnerTests {
  @Test func credentialRoundTrip() {
    let account = "test-\(UUID().uuidString)"
    func perform(_ method: String, _ value: String? = nil) -> Any? {
      var args = ["key": account]
      args["value"] = value
      return DeviceCredentialStore.perform(FlutterMethodCall(methodName: method, arguments: args))
    }
    defer { _ = perform("delete") }

    #expect(perform("read") == nil)
    #expect(perform("write", "首个") == nil)
    #expect(perform("read") as? String == "首个")
    #expect(perform("write", "更新") == nil)
    #expect(perform("read") as? String == "更新")
    #expect(perform("delete") == nil)
    #expect(perform("read") == nil)
    #expect(perform("delete") == nil)
  }

  @Test func rejectMalformedCredentials() {
    for args in [["key": ""], ["key": "missing-value"], ["value": "missing-key"]] {
      let call = FlutterMethodCall(methodName: "write", arguments: args)
      #expect((DeviceCredentialStore.perform(call) as? FlutterError)?.code == "invalid_args")
    }
  }

  @Test func localDiscoveryAndFirmwareTypes() throws {
    let info = try #require(Bundle.main.infoDictionary)
    let services = try #require(info["NSBonjourServices"] as? [String])
    #expect(services.contains("_http._tcp"))
    for key in ["NSBluetoothAlwaysUsageDescription", "NSLocalNetworkUsageDescription"] {
      let usage = try #require(info[key] as? String)
      #expect(!usage.isEmpty)
    }
    let firmware = try #require(UTType(filenameExtension: "xhota"))
    #expect(firmware.identifier == "top.hylcreative.xuanhui.xhota")
    #expect(firmware.conforms(to: .data))
  }
}
