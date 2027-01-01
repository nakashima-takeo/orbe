import CryptoKit
import Foundation
import OrbeRemoteClient
import UIKit

extension DeviceKey {
  static func makeInSecureEnclave() throws -> Data {
    var error: Unmanaged<CFError>?
    guard
      let access = SecAccessControlCreateWithFlags(
        nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error)
    else { throw error?.takeRetainedValue() ?? CocoaError(.featureUnsupported) }
    return try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access).dataRepresentation
  }

  init(inSecureEnclave data: Data) throws {
    self.init(try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: data))
  }
}

extension KeyAccess {
  static let whileUnlocked = KeyAccess(
    isAllowed: { UIApplication.shared.isProtectedDataAvailable },
    changes: {
      AsyncStream { continuation in
        nonisolated(unsafe) let observer = NotificationCenter.default.addObserver(
          forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil,
          queue: nil
        ) { _ in continuation.yield() }
        continuation.onTermination = { _ in NotificationCenter.default.removeObserver(observer) }
      }
    })
}
