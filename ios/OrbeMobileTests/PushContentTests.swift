import Foundation
import OrbeRemoteWire
import Testing
import UserNotifications

@testable import OrbeMobile

struct PushContentTests {
  static let waiting = "エージェントが入力を待っています"

  let macID = UUID()
  let keys = FakePushKeys()

  func notification(
    _ details: PushDetails, for key: PushKeys.Key, kind: String = "waiting"
  ) throws -> UNMutableNotificationContent {
    var message = PushMessage(
      aps: .init(body: Self.waiting, sound: "default", interruptionLevel: .timeSensitive),
      orbe: .init(
        macId: macID, kind: .waiting, tabId: 1,
        details: try SealedPushDetails(
          details, from: macID, to: key.publicKey.compressedRepresentation)))
    message.orbe.kind = kind
    let content = UNMutableNotificationContent()
    content.body = Self.waiting
    content.userInfo = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(message)) as? [String: Any])
    return content
  }

  func texts(_ content: UNNotificationContent) -> [String] {
    [content.title, content.subtitle, content.body]
  }

  @Test(
    "復号できた通知は、知らない種類でも、題名に workspace とジョブ、2 行目に Mac とエージェント、本文の後ろに見出しを出し、押したときに開く対象を保つ",
    arguments: [
      (
        "waiting",
        PushDetails(
          macName: "MacBook Pro", workspace: "orbe-core", agent: "claude", heading: "rm -rf build"),
        ["orbe-core", "MacBook Pro · claude", "\(waiting)\nrm -rf build"]
      ),
      (
        "paused",
        PushDetails(
          macName: "書斎の Mac", workspace: "orbe-core", job: .init(jobId: "nightly", name: "夜間テスト")),
        ["orbe-core · 夜間テスト", "書斎の Mac", waiting]
      ),
    ])
  func opensDetails(kind: String, details: PushDetails, expected: [String]) throws {
    let key = PushKeys.Key()
    keys[macID] = key
    let content = try notification(details, for: key, kind: kind)
    let subject = try #require(PushSubject(content))
    let opened = content.opened(with: keys.keys)
    #expect(texts(opened) == expected)
    #expect(PushSubject(opened) == subject)
  }

  @Test("鍵が無い・鍵を読めない・別の鍵で暗号化されている・形が違う通知は、届いたまま出す") func keepsUnreadable() throws {
    let key = PushKeys.Key()
    let content = try notification(
      PushDetails(macName: "MacBook Pro", workspace: "orbe-core"), for: key)
    let original = ["", "", Self.waiting]
    #expect(texts(content.opened(with: keys.keys)) == original)
    keys[macID] = PushKeys.Key()
    #expect(texts(content.opened(with: keys.keys)) == original)
    keys[macID] = key
    keys.isLocked = true
    #expect(texts(content.opened(with: keys.keys)) == original)
    keys.isLocked = false
    #expect(texts(content.opened(with: keys.keys)) == ["orbe-core", "MacBook Pro", Self.waiting])
    for orbe in ["文字列", ["kind": "waiting"]] as [Any] {
      content.userInfo = ["orbe": orbe]
      #expect(texts(content.opened(with: keys.keys)) == original)
    }
  }
}
