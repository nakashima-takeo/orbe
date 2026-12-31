import OrbeJobCore
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testMenubarArrival() throws {
    let t0 = Date()
    let store = AttentionStore()
    let driver = MenuBarArrivalDriver()
    let seeded = [
      AttentionRow(
        source: .tab(9001), workspaceName: "orbe-remote-ios", title: "CI 修復", state: "done",
        message: "build OK — 変更なし", stateChangedAt: t0.addingTimeInterval(-480)),
      AttentionRow(
        source: .tab(9002), workspaceName: "api-gateway", title: "deploy スクリプト整理",
        state: "waiting", message: "ビルド成果物の掃除方法を選んでください。",
        stateChangedAt: t0.addingTimeInterval(-45)),
    ]
    let arriving = AttentionRow(
      source: .tab(9003), workspaceName: "orbe-core", title: "emit API 移行", state: "waiting",
      message: "Bash の許可が必要です — bin/rails db:migrate", stateChangedAt: t0)
    try flow(
      "menubar_arrival", size: NSSize(width: 420, height: 64),
      render: { menuBarSnapshot(store: store, phase: driver.phase) },
      steps: [
        ("quiet", {}),
        ("seeded", { store.apply(rows: seeded) }),
        (
          "arrive",
          {
            store.noteTransient(.tab(arriving), dwell: 22, now: t0)
            driver.arrived(at: t0)
          }
        ),
        (
          "expand_half",
          {
            store.apply(rows: seeded + [arriving])
            driver.tick(now: t0.addingTimeInterval(0.42))
          }
        ),
        ("open", { driver.tick(now: t0.addingTimeInterval(0.84)) }),
        ("gloss_mid", { driver.tick(now: t0.addingTimeInterval(1.57)) }),
        ("dwell", { driver.tick(now: t0.addingTimeInterval(5)) }),
        (
          "collapse_half",
          {
            driver.expired(at: t0.addingTimeInterval(22))
            driver.tick(now: t0.addingTimeInterval(22.3))
          }
        ),
        (
          "closed",
          {
            if driver.tick(now: t0.addingTimeInterval(22.6)) { store.transient = nil }
          }
        ),
      ])
  }

  func testMenubarArrivalFirst() throws {
    let t0 = Date()
    let store = AttentionStore()
    let driver = MenuBarArrivalDriver()
    let arriving = AttentionRow(
      source: .tab(9101), workspaceName: "orbe-core", title: "emit API 移行", state: "waiting",
      message: "Bash の許可が必要です", stateChangedAt: t0)
    try flow(
      "menubar_arrival_first", size: NSSize(width: 420, height: 64),
      render: { menuBarSnapshot(store: store, phase: driver.phase) },
      steps: [
        ("quiet", {}),
        (
          "arrive",
          {
            store.noteTransient(.tab(arriving), dwell: 22, now: t0)
            driver.arrived(at: t0)
          }
        ),
        (
          "expand_half",
          {
            store.apply(rows: [arriving])
            driver.tick(now: t0.addingTimeInterval(0.42))
          }
        ),
        ("open", { driver.tick(now: t0.addingTimeInterval(0.84)) }),
        (
          "collapse_half",
          {
            driver.expired(at: t0.addingTimeInterval(22))
            driver.tick(now: t0.addingTimeInterval(22.3))
          }
        ),
        (
          "closed",
          {
            if driver.tick(now: t0.addingTimeInterval(22.6)) { store.transient = nil }
          }
        ),
      ])
  }

  func testMenubarDismiss() throws {
    let t0 = Date()
    let store = AttentionStore()
    let driver = MenuBarArrivalDriver()
    let arriving = AttentionRow(
      source: .tab(9201), workspaceName: "orbe-core", title: "emit API 移行", state: "waiting",
      message: "Bash の許可が必要です — bin/rails db:migrate", stateChangedAt: t0)
    try flow(
      "menubar_dismiss", size: NSSize(width: 420, height: 64),
      render: { menuBarSnapshot(store: store, phase: driver.phase) },
      steps: [
        (
          "open",
          {
            store.noteTransient(.tab(arriving), dwell: 22, now: t0)
            store.apply(rows: [arriving])
            driver.arrived(at: t0)
            driver.tick(now: t0.addingTimeInterval(0.84))
          }
        ),
        ("dismiss", { driver.dismissed(at: t0.addingTimeInterval(5)) }),
        ("collapse_half", { driver.tick(now: t0.addingTimeInterval(5.09)) }),
        (
          "closed",
          {
            if driver.tick(now: t0.addingTimeInterval(5.18)) { store.transient = nil }
          }
        ),
      ])
  }

  func testMenubarJobWait() throws {
    let t0 = Date()
    let store = AttentionStore()
    let driver = MenuBarArrivalDriver()
    let wait = ConversationWait(
      conversation: UUID(), run: UUID(), job: JobKey(workspace: UUID(), id: "nightly-review"),
      name: "nightly-review", notify: .onFailure, since: t0)
    let pill = try jobPill(for: wait)
    let waiting = AttentionRow(
      source: .job(wait), workspaceName: "orbe-core", title: wait.name, state: "waiting",
      message: nil, stateChangedAt: wait.since)
    let agent = AttentionRow(
      source: .tab(9401), workspaceName: "orbe-core", title: "emit API 移行", state: "done",
      message: "完了", stateChangedAt: t0)
    try flow(
      "menubar_job_wait", size: NSSize(width: 420, height: 64),
      render: { menuBarSnapshot(store: store, phase: driver.phase) },
      steps: [
        ("agent_count", { store.apply(rows: [agent]) }),
        (
          "expand_half",
          {
            store.noteTransient(pill, dwell: 22, now: t0)
            store.apply(rows: [waiting, agent])
            driver.arrived(at: t0)
            driver.tick(now: t0.addingTimeInterval(0.42))
          }
        ),
        ("open", { driver.tick(now: t0.addingTimeInterval(0.84)) }),
        (
          "waiting_count",
          {
            driver.expired(at: t0.addingTimeInterval(22))
            if driver.tick(now: t0.addingTimeInterval(22.6)) { store.transient = nil }
          }
        ),
        (
          "reminded",
          {
            store.noteTransient(pill, dwell: 22, now: t0.addingTimeInterval(30))
            driver.arrived(at: t0.addingTimeInterval(30))
            driver.tick(now: t0.addingTimeInterval(30.84))
          }
        ),
        (
          "answered",
          {
            store.waitEnded(wait)
            store.apply(rows: [agent])
            XCTAssertEqual(store.transient?.retracted, true)
            driver.dismissed(at: t0.addingTimeInterval(35))
            driver.tick(now: t0.addingTimeInterval(35.09))
          }
        ),
        (
          "closed",
          {
            if driver.tick(now: t0.addingTimeInterval(35.18)) { store.transient = nil }
          }
        ),
      ])
  }
}

private func jobPill(for wait: ConversationWait) throws -> AttentionStore.TransientContent {
  try .job(
    XCTUnwrap(JobNotice(wait)),
    status: LocalizationStore(language: .ja).string(.menubarJobWaiting))
}

private func menuBarSnapshot(store: AttentionStore, phase: MenuBarArrival.Phase) -> some View {
  MenuBarStatusView(store: store, ui: MenuBarUIState(), phase: phase)
    .fixedSize()
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    .padding(.horizontal, Theme.Space.phrase)
    .background(Color.theme.bgBase)
}
