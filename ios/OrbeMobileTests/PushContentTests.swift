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
    _ details: PushDetails, for key: PushKeys.Key
  ) throws -> UNMutableNotificationContent {
    let message = PushMessage(
      aps: .init(body: Self.waiting, sound: "default", interruptionLevel: .timeSensitive),
      orbe: .init(
        macId: macID, kind: .waiting, tabId: 1,
        details: try SealedPushDetails(
          details, from: macID, to: key.publicKey.compressedRepresentation)))
    let content = UNMutableNotificationContent()
    content.body = Self.waiting
    content.userInfo = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(message)) as? [String: Any])
    return content
  }

  @Test(
    "復号できた通知は、題名に作業、2 行目に Mac とエージェント、本文の後ろに見出しを出す",
    arguments: [
      (
        PushDetails(
          macName: "MacBook Pro", workspace: "orbe-core", agent: "claude", heading: "rm -rf build"),
        ["orbe-core", "MacBook Pro · claude", "\(waiting)\nrm -rf build"]
      ),
      (
        PushDetails(
          macName: "書斎の Mac", workspace: "orbe-core", job: .init(jobId: "nightly", name: "夜間テスト")),
        ["orbe-core · 夜間テスト", "書斎の Mac", waiting]
      ),
    ])
  func opensDetails(details: PushDetails, texts: [String]) throws {
    let key = PushKeys.Key()
    keys[macID] = key
    let opened = try notification(details, for: key).opened(with: keys.keys)
    #expect([opened.title, opened.subtitle, opened.body] == texts)
  }

  @Test("鍵が無い・鍵を読めない・別の鍵で暗号化されている・形が違う通知は、届いたまま出す") func keepsUnreadable() throws {
    let key = PushKeys.Key()
    let content = try notification(PushDetails(macName: "", workspace: "orbe-core"), for: key)
    #expect(content.opened(with: keys.keys) === content)
    keys[macID] = PushKeys.Key()
    #expect(content.opened(with: keys.keys) === content)
    keys[macID] = key
    keys.isLocked = true
    #expect(content.opened(with: keys.keys) === content)
    keys.isLocked = false
    #expect(content.opened(with: keys.keys) !== content)
    for orbe in ["文字列", ["kind": "waiting"]] as [Any] {
      content.userInfo = ["orbe": orbe]
      #expect(content.opened(with: keys.keys) === content)
    }
  }
}
