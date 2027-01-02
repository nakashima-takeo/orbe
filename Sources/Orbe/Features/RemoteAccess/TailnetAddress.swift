import Darwin
import Foundation
import SystemConfiguration
import os

struct TailnetAddress: Equatable {
  struct Range {
    static let tailscale = Range(prefix: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0])

    let prefix: [UInt8]

    func contains(_ address: TailnetAddress) -> Bool { address.bytes.starts(with: prefix) }
  }

  private let bytes: [UInt8]

  init(_ address: in6_addr) {
    bytes = withUnsafeBytes(of: address) { Array($0) }
  }

  init?(_ text: String) {
    var address = in6_addr()
    guard inet_pton(AF_INET6, text, &address) == 1 else { return nil }
    self.init(address)
  }

  var value: in6_addr {
    bytes.withUnsafeBytes { $0.loadUnaligned(as: in6_addr.self) }
  }

  var text: String {
    var address = value
    var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
    inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count))
    return String(cString: buffer)
  }
}

@MainActor
protocol TailnetAddressMonitoring: AnyObject {
  var address: TailnetAddress? { get }
  func readOnce() -> TailnetAddress?
  func start(onChange: @escaping () -> Void)
  func stop()
}

@MainActor
final class SystemTailnetAddressMonitor: TailnetAddressMonitoring {
  private static let interfaces = ["State:/Network/Interface/utun[0-9]+/IPv6"] as CFArray

  private(set) var address: TailnetAddress?
  private var store: SCDynamicStore?
  private var onChange: () -> Void = {}

  func readOnce() -> TailnetAddress? {
    SCDynamicStoreCreate(nil, "Orbe" as CFString, nil, nil).flatMap(Self.address)
  }

  func start(onChange: @escaping () -> Void) {
    guard store == nil else { return }
    self.onChange = onChange
    var context = SCDynamicStoreContext(
      version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
      retain: { info in
        UnsafeRawPointer(
          Unmanaged<SystemTailnetAddressMonitor>.fromOpaque(info).retain().toOpaque())
      },
      release: { info in Unmanaged<SystemTailnetAddressMonitor>.fromOpaque(info).release() },
      copyDescription: nil)
    let changed: SCDynamicStoreCallBack = { _, _, info in
      guard let info else { return }
      let monitor = Unmanaged<SystemTailnetAddressMonitor>.fromOpaque(info).takeUnretainedValue()
      MainActor.assumeIsolated { monitor.read() }
    }
    guard let store = SCDynamicStoreCreate(nil, "Orbe" as CFString, changed, &context),
      SCDynamicStoreSetNotificationKeys(store, nil, Self.interfaces),
      SCDynamicStoreSetDispatchQueue(store, .main)
    else {
      let code = SCError()
      let reason = String(cString: SCErrorString(code))
      Log.remote.warning("cannot watch network addresses: \(code) (\(reason, privacy: .public))")
      return
    }
    self.store = store
    address = Self.address(in: store)
  }

  func stop() {
    if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
    store = nil
    address = nil
    onChange = {}
  }

  private func read() {
    guard let store else { return }
    let current = Self.address(in: store)
    guard current != address else { return }
    address = current
    onChange()
  }

  private static func address(in store: SCDynamicStore) -> TailnetAddress? {
    let states = SCDynamicStoreCopyMultiple(store, nil, interfaces) as? [String: [String: Any]]
    return (states ?? [:]).sorted { $0.key < $1.key }
      .flatMap { $0.value[kSCPropNetIPv6Addresses as String] as? [String] ?? [] }
      .compactMap { TailnetAddress($0) }
      .first { TailnetAddress.Range.tailscale.contains($0) }
  }
}
