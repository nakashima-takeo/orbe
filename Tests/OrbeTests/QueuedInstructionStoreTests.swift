import Foundation
import OrbeSessionLog
import OrbeTestSupport
import XCTest

@testable import Orbe

final class QueuedInstructionStoreTests: OrbeTestCase {
  private let harness = QueuedConversation.harness(UUID())
  private var file = URL(fileURLWithPath: "/")

  override func setUpWithError() throws {
    try super.setUpWithError()
    file = try workspacesFile().deletingLastPathComponent()
      .appendingPathComponent("queued-instructions.json")
  }

  private func terminal(_ sessionId: String) throws -> QueuedConversation {
    .terminal(try XCTUnwrap(SessionEvent.Agent(command: "claude", sessionId: sessionId)))
  }

  private func instruction(_ text: String) -> QueuedInstruction {
    QueuedInstruction(id: UUID(), text: text)
  }

  func testInstructionsRemainInOrderForEachConversation() throws {
    let (first, second, third) = (instruction("1"), instruction("2\n続き"), instruction("3"))
    let conversation = try terminal("s-1")
    let store = QueuedInstructionStore()
    for item in [first, second, third] { try store.append(item, to: conversation) }
    store.replace(harness, with: [second])
    XCTAssertTrue(try store.remove(first.id, from: conversation))
    XCTAssertFalse(try store.remove(first.id, from: conversation))

    let reopened = QueuedInstructionStore()
    XCTAssertEqual(reopened.instructions(of: conversation), [second, third])
    XCTAssertEqual(reopened.instructions(of: harness), [second])
    XCTAssertEqual(
      try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)

    reopened.removeAll(except: [harness])
    XCTAssertEqual(QueuedInstructionStore().instructions(of: conversation), [])
    XCTAssertEqual(QueuedInstructionStore().instructions(of: harness), [second])
  }

  func testAChangeThatCannotBeSavedIsNotMade() throws {
    let (saved, added) = (instruction("1"), instruction("2"))
    let store = QueuedInstructionStore()
    try store.append(saved, to: harness)
    let folder = file.deletingLastPathComponent().path
    XCTAssertEqual(chmod(folder, 0o500), 0)
    defer { XCTAssertEqual(chmod(folder, 0o700), 0) }

    XCTAssertThrowsError(try store.append(added, to: harness))
    XCTAssertThrowsError(try store.remove(saved.id, from: harness))
    XCTAssertEqual(store.instructions(of: harness), [saved])
  }

  func testAnUnreadableFileIsSetAsideAndTheNextInstructionIsSaved() throws {
    try Data("{".utf8).write(to: file)
    let store = QueuedInstructionStore()
    XCTAssertEqual(store.instructions(of: harness), [])
    let names = try FileManager.default.contentsOfDirectory(
      atPath: file.deletingLastPathComponent().path)
    XCTAssertEqual(names.filter { $0.hasPrefix("queued-instructions-broken-") }.count, 1)

    let next = instruction("1")
    try store.append(next, to: harness)
    XCTAssertEqual(QueuedInstructionStore().instructions(of: harness), [next])
  }
}
