import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  private struct Unsaved {
    let store: HarnessConversationStore
    let clock = ManualClock()
    let id: String

    @MainActor
    init(origin: HarnessConversationOrigin = .manual, in tests: HarnessConversationStoreTests) {
      store = HarnessConversationStore(
        opening: HarnessConversationPersistence.open(), clock: clock.makeTimers().clock)
      id = tests.seedConversation(in: store, origin: origin, entries: [.message(text: "first")])
    }

    @MainActor
    func sync(
      _ text: String, at seq: Int = 1, clearClosure: Bool = false, isFinal: Bool = true,
      origin: HarnessConversationOrigin = .manual, id: String? = nil
    ) -> Bool {
      store.syncConversation(
        .init(
          conversationId: id ?? self.id, cwd: "/repo/wt", workspaceId: defaultWorkspaceId,
          workspaceRootPath: "/repo", title: "初回会話", createdAt: baseTime, updatedAt: baseTime,
          clearClosure: clearClosure, origin: origin,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
              model: "fake-small", agentSessionId: "agent-s1", startSeq: seq,
              newEntries: [.message(text: text)])
          ]), isFinal: isFinal)
    }

    @MainActor
    func close(after seconds: TimeInterval = 0) -> Bool {
      store.markClosed(
        id: id, closure: .init(closedAt: baseTime + seconds, origin: .gesture), onlyIfOpen: true)
    }

    @MainActor
    func passRetryInterval() { clock.advance(by: HarnessConversationStore.saveRetryInterval) }

    @MainActor
    var saved: HarnessSavedConversation? {
      get throws { try store.database?.loadConversation(id: id) }
    }
  }

  private func texts(_ conversation: HarnessSavedConversation?) -> [String]? {
    conversation?.sessions[0].entries.compactMap {
      if case .message(let text) = $0 { text } else { nil }
    }
  }

  func testChangesThatCouldNotBeSavedAreShownAndSavedLater() throws {
    let unsaved = Unsaved(in: self)
    let (store, id) = (unsaved.store, unsaved.id)
    defer { store.close() }

    try withFullDisk(in: harnessConversationsFolder()) {
      XCTAssertTrue(unsaved.sync("second"))
      XCTAssertTrue(unsaved.close())
      unsaved.passRetryInterval()

      XCTAssertEqual(try texts(unsaved.saved), ["first"], "前提: 書けていない")
      XCTAssertEqual(texts(try store.loadConversation(id: id)), ["first", "second"])
      XCTAssertEqual(try store.listConversations(restorableOnly: true).map(\.id), [id])
      XCTAssertEqual(store.readOnlyCanonicalCwd(for: id), "/repo/wt")
    }
    unsaved.passRetryInterval()

    XCTAssertEqual(try texts(unsaved.saved), ["first", "second"])
    XCTAssertEqual(try unsaved.saved?.closure?.closedAt, Self.baseTime)
    XCTAssertEqual(unsaved.clock.scheduled, [])
  }

  func testAConversationThatWasNeverSavedIsKeptWhole() throws {
    let unsaved = Unsaved(in: self)
    let (store, id) = (unsaved.store, UUID())
    defer { store.close() }
    let scope = HarnessConversationScope.conversation(id)
    store.saveStash([.init(seq: 1, text: "控え")], scope: scope)

    try withFullDisk(in: harnessConversationsFolder()) {
      XCTAssertTrue(unsaved.sync("only", at: 0, origin: .job, id: id.uuidString))
      XCTAssertTrue(
        store.markClosed(
          id: id.uuidString, closure: .init(closedAt: Self.baseTime, origin: .gesture),
          onlyIfOpen: true))

      XCTAssertNil(try store.database?.loadConversation(id: id.uuidString), "前提: 書けていない")
      XCTAssertEqual(store.readOnlyCanonicalCwd(for: id.uuidString), "/repo/wt")
      XCTAssertTrue(store.isJobConversation(id))
    }
    store.scheduleComposerDraftSave("書きかけ", scope: scope)
    store.finalizeTabClose(conversationId: id, isHeldByJob: false)
    XCTAssertEqual(try store.requireDatabase().loadComposerDraft(scope: scope), "書きかけ")
    unsaved.passRetryInterval()

    let saved = try store.database?.loadConversation(id: id.uuidString)
    XCTAssertEqual(texts(saved), ["only"])
    XCTAssertEqual(saved?.closure?.closedAt, Self.baseTime)
    XCTAssertEqual(try store.loadStash(scope: scope).map(\.text), ["控え"])
  }

  func testAConversationIsNotMarkedClosedBeforeItsContentsAreSaved() throws {
    let unsaved = Unsaved(in: self)
    defer { unsaved.store.close() }
    try withFullDisk(in: harnessConversationsFolder()) {
      XCTAssertTrue(unsaved.sync("second"))
    }

    XCTAssertTrue(unsaved.close())

    XCTAssertNotNil(try unsaved.saved?.closure)
    XCTAssertEqual(try texts(unsaved.saved), ["first", "second"])
  }

  func testUnsavedChangesLargerThanTheCacheAreReadable() throws {
    let unsaved = Unsaved(in: self)
    defer { unsaved.store.close() }
    try unsaved.store.database?.db.exec("PRAGMA cache_size = 10; PRAGMA cache_spill = 10")
    let text = String(repeating: "x", count: 4_000_000)

    try withFullDisk(in: harnessConversationsFolder()) {
      XCTAssertTrue(unsaved.sync(text))

      XCTAssertEqual(
        texts(try unsaved.store.loadConversation(id: unsaved.id))?.map(\.count), [5, text.count])
      XCTAssertEqual(try unsaved.store.listConversations().map(\.id), [unsaved.id])
    }
    unsaved.passRetryInterval()

    XCTAssertEqual(try texts(unsaved.saved)?.map(\.count), [5, text.count])
  }

  func testAContinuedConversationFollowsItsUnsavedChanges() throws {
    let unsaved = Unsaved(in: self)
    defer { unsaved.store.close() }

    try withFullDisk(in: harnessConversationsFolder()) {
      XCTAssertTrue(unsaved.sync("second"))
      XCTAssertTrue(unsaved.close())
      XCTAssertFalse(unsaved.sync("third", at: 2, clearClosure: true, isFinal: false))
    }
    unsaved.passRetryInterval()

    XCTAssertEqual(try texts(unsaved.saved), ["first", "second"])
    XCTAssertNil(try unsaved.saved?.closure, "開き直した会話を、前に閉じた印で閉じている")

    XCTAssertTrue(unsaved.sync("third", at: 2, clearClosure: true, isFinal: false))
    XCTAssertEqual(try texts(unsaved.saved), ["first", "second", "third"])
  }

  func testTheFirstClosureOfAnUnopenedConversationRemains() throws {
    let unsaved = Unsaved(in: self)
    defer { unsaved.store.close() }

    try withFullDisk(in: harnessConversationsFolder()) {
      XCTAssertTrue(unsaved.close())
      XCTAssertTrue(unsaved.close(after: 60))
    }
    unsaved.passRetryInterval()

    XCTAssertEqual(try unsaved.saved?.closure?.closedAt, Self.baseTime)
  }

  func testDeletedConversationsDoNotReturn() throws {
    let deletions: [(HarnessConversationOrigin, (Unsaved) throws -> Void)] = [
      (.manual, { try $0.store.deleteConversation(id: $0.id) }),
      (.manual, { XCTAssertEqual($0.store.pruneClosedConversations(limit: 0), 1) }),
      (
        .job,
        { unsaved in
          let id = try XCTUnwrap(UUID(uuidString: unsaved.id))
          XCTAssertTrue(unsaved.store.isJobConversation(id))
          try unsaved.store.deleteJobConversations(unsaved.store.jobConversations().map(\.id))
        }
      ),
    ]
    for (index, (origin, delete)) in deletions.enumerated() {
      let unsaved = Unsaved(origin: origin, in: self)
      let scope = HarnessConversationScope.conversation(try XCTUnwrap(UUID(canonical: unsaved.id)))
      unsaved.store.saveStash([.init(seq: 1, text: "stash")], scope: scope)
      unsaved.store.scheduleComposerDraftSave("draft", scope: scope)
      unsaved.store.flushPendingComposerDrafts()
      XCTAssertEqual(try unsaved.store.loadComposerDraft(scope: scope), "draft")
      let unwritten = UUID().uuidString
      try withFullDisk(in: harnessConversationsFolder()) {
        XCTAssertTrue(unsaved.sync("second", origin: origin))
        XCTAssertTrue(unsaved.close())
        XCTAssertTrue(unsaved.sync("only", at: 0, origin: .job, id: unwritten))
      }

      unsaved.store.scheduleComposerDraftSave("modified", scope: scope)
      try delete(unsaved)
      unsaved.passRetryInterval()

      XCTAssertNil(try unsaved.saved, "\(index)")
      XCTAssertEqual(try unsaved.store.loadStash(scope: scope), [])
      XCTAssertNil(try unsaved.store.loadComposerDraft(scope: scope))
      XCTAssertEqual(
        try unsaved.store.listConversations().map(\.id), origin == .job ? [] : [unwritten],
        "\(index)")
      try unsaved.store.deleteConversation(id: unwritten)
      unsaved.store.close()
    }
  }

  func testDeletingJobConversationsOnAFullDiskDiscardsTheirUnsavedChanges() throws {
    let unsaved = Unsaved(origin: .job, in: self)
    let store = unsaved.store
    defer { store.close() }
    let job = try XCTUnwrap(UUID(uuidString: unsaved.id))
    let (unwritten, manual) = (UUID(), UUID())

    try withFullDisk(in: harnessConversationsFolder()) {
      XCTAssertTrue(unsaved.sync("second", origin: .job))
      XCTAssertTrue(unsaved.sync("only", at: 0, origin: .job, id: unwritten.uuidString))
      XCTAssertTrue(unsaved.sync("only", at: 0, id: manual.uuidString))

      try store.deleteJobConversations([unwritten, manual])
      XCTAssertThrowsError(try store.deleteJobConversations([job]), "前提: 行を消せない")
    }
    unsaved.passRetryInterval()

    XCTAssertEqual(try texts(unsaved.saved), ["first"])
    XCTAssertEqual(
      Set(try store.listConversations().map(\.id)), [unsaved.id, manual.uuidString])
  }

  func testDeletingJobConversationsThatCannotBeReadFails() throws {
    let unsaved = Unsaved(origin: .job, in: self)
    defer { unsaved.store.close() }
    try unsaved.store.database?.db.exec("ALTER TABLE conversations RENAME TO unreadable")

    XCTAssertThrowsError(
      try unsaved.store.deleteJobConversations([XCTUnwrap(UUID(uuidString: unsaved.id))]))
  }

  func testChangesThatCanNeverBeSavedAreNotHeld() throws {
    let unsaved = Unsaved(in: self)
    defer { unsaved.store.close() }

    XCTAssertFalse(unsaved.sync("gap", at: 5))

    XCTAssertEqual(unsaved.clock.scheduled, [])
    XCTAssertEqual(texts(try unsaved.store.loadConversation(id: unsaved.id)), ["first"])
  }

  func testABrokenDatabaseIsNotRetried() throws {
    let unsaved = Unsaved(in: self)
    try withFullDisk(in: harnessConversationsFolder()) {
      XCTAssertTrue(unsaved.sync("second"))
    }
    XCTAssertEqual(unsaved.clock.scheduled.count, 1)
    try unsaved.store.database?.db.exec(
      "PRAGMA ignore_check_constraints = ON; UPDATE conversations SET closed_at = 1")

    XCTAssertThrowsError(try unsaved.store.listConversations())

    XCTAssertFalse(unsaved.store.isAvailable)
    XCTAssertEqual(unsaved.clock.scheduled, [])
  }

  func testClosingTheStoreTriesOnceMore() throws {
    for hasSpace in [true, false] {
      let unsaved = Unsaved(in: self)
      try withFullDisk(in: harnessConversationsFolder()) {
        XCTAssertTrue(unsaved.sync("second"))
        if !hasSpace { unsaved.store.close() }
      }
      unsaved.store.close()

      XCTAssertEqual(unsaved.clock.scheduled, [])
      let reopened = openStore()
      defer { reopened.close() }
      XCTAssertEqual(
        texts(try reopened.loadConversation(id: unsaved.id)),
        hasSpace ? ["first", "second"] : ["first"])
    }
  }
}
