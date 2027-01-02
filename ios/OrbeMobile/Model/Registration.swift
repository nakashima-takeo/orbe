import Foundation

struct Registration: Hashable, Sendable {
  enum CodeFailure: Error {
    case unrecognized, newerFormat
  }

  enum Failure: Error, Hashable {
    case unreachable(Mac.Obstacle)
    case infoMismatch, endpointNotChanged, expired, used, declined, rejected, refused
    case notSavedOnMac, notSavedOnPhone, cancelled
  }

  enum Outcome {
    case registered, endpointChanged
  }

  enum Removal {
    case confirmed, unconfirmed, notSaved
  }

  struct Confirmation: Equatable {
    let number: String
    var isAccepted = false
  }

  let macID: Mac.ID
  let macName: String
  let code: String
  var macWithChangedKey: String?
}

extension Registration {
  static func deviceName(_ text: String) -> String {
    let visible = text.unicodeScalars.filter {
      !$0.properties.isDefaultIgnorableCodePoint && $0.properties.generalCategory != .control
    }
    let name = String(String.UnicodeScalarView(visible))
    return String(name.trimmingCharacters(in: .whitespaces).prefix(64))
      .trimmingCharacters(in: .whitespaces)
  }
}
