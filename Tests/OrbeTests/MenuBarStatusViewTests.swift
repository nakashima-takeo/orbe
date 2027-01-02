import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class MenuBarStatusViewTests: OrbeTestCase {

  private let anyDwell: TimeInterval = 7

  private func fittingSize(
    store: AttentionStore, phase: MenuBarArrival.Phase, ui: MenuBarUIState = MenuBarUIState()
  ) -> NSSize {
    let host = NSHostingView(rootView: MenuBarStatusView(store: store, ui: ui, phase: phase))
    host.layoutSubtreeIfNeeded()
    return host.fittingSize
  }

  private func row(tabId: Int = 1, state: String, message: String? = nil) -> AttentionRow {
    AttentionRow(
      source: .tab(tabId), workspaceName: "ws", title: "tab", state: state, message: message,
      stateChangedAt: Date())
  }

  func testQuietAndCountPillFitMenuBar() {
    let quiet = fittingSize(store: AttentionStore(), phase: .closed)
    XCTAssertGreaterThan(quiet.width, 0)
    XCTAssertLessThanOrEqual(quiet.height, 22)

    let store = AttentionStore()
    store.apply(rows: [row(state: "waiting"), row(state: "done")])
    let count = fittingSize(store: store, phase: .closed)
    XCTAssertGreaterThan(count.width, quiet.width)
    XCTAssertLessThanOrEqual(count.height, 22)
  }

  private func transientStore(
    workspace: String, mac: String? = nil, message: String
  ) -> AttentionStore {
    let store = AttentionStore()
    let row = AttentionRow(
      source: .tab(1), workspaceName: workspace, mac: mac, title: "tab", state: "waiting",
      message: message, stateChangedAt: Date())
    store.apply(rows: [row])
    store.noteTransient(.tab(row), dwell: anyDwell)
    return store
  }

  private func renderedWidth(store: AttentionStore, proposedWidth: CGFloat) -> CGFloat {
    NSHostingController(
      rootView: MenuBarStatusView(store: store, ui: MenuBarUIState(), phase: .open)
    )
    .sizeThatFits(in: NSSize(width: proposedWidth, height: 40)).width
  }

  func testTransientPillCapsOverallWidth() {
    let store = AttentionStore()
    let longRow = AttentionRow(
      source: .tab(1), workspaceName: String(repeating: "workspace-name-", count: 10),
      title: "tab", state: "waiting",
      message: String(repeating: "とても長い文言 ", count: 40), stateChangedAt: Date())
    store.apply(rows: [longRow])
    store.noteTransient(.tab(longRow), dwell: anyDwell)
    let size = fittingSize(store: store, phase: .open)
    XCTAssertLessThanOrEqual(
      size.width, MenuBarStatusView.transientMaxWidth + Theme.Space.hair * 2)
    XCTAssertLessThanOrEqual(size.height, 22)
  }

  func testMacNameWidensAShortPillAndStaysInsideTheCapForALongOne() {
    func width(mac: String?, message: String) -> CGFloat {
      fittingSize(
        store: transientStore(workspace: shortWS, mac: mac, message: message), phase: .open
      )
      .width
    }
    XCTAssertGreaterThan(
      width(mac: "Mac mini", message: shortMessage), width(mac: nil, message: shortMessage))
    XCTAssertLessThanOrEqual(
      width(mac: String(repeating: "Mac mini ", count: 10), message: longMessage),
      MenuBarStatusView.transientMaxWidth + Theme.Space.hair * 2)
  }

  func testTransientPillHugsContentRegardlessOfProposedWidth() {
    for (ws, message) in [
      (shortWS, longMessage), (shortWS, shortMessage),
      (longWS, longMessage), (longWS, shortMessage),
    ] {
      let store = transientStore(workspace: ws, message: message)
      XCTAssertEqual(
        renderedWidth(store: store, proposedWidth: 500),
        fittingSize(store: store, phase: .open).width,
        accuracy: 2, "ws=\(ws) message=\(message): 広い提案でも内容幅へハグする")
    }
  }

  func testTransientPillGivesSpareWidthToMessage() {
    XCTAssertEqual(
      fittingSize(store: transientStore(workspace: shortWS, message: longMessage), phase: .open)
        .width,
      fittingSize(store: transientStore(workspace: longWS, message: longMessage), phase: .open)
        .width,
      accuracy: 12, "長い本文では WS 名の長短によらず予算を使い切る")
  }

  func testTransientPillWorkspaceSlotHugsName() {
    XCTAssertLessThan(
      fittingSize(store: transientStore(workspace: shortWS, message: shortMessage), phase: .open)
        .width,
      fittingSize(store: transientStore(workspace: longWS, message: shortMessage), phase: .open)
        .width,
      "WS 名が短ければピルはそのぶん狭い（スロットが上限いっぱいを取らない）")
  }

  func testTransientPillShrinksForShortMessage() {
    for ws in [shortWS, longWS] {
      XCTAssertLessThan(
        fittingSize(store: transientStore(workspace: ws, message: shortMessage), phase: .open)
          .width, 250,
        "ws=\(ws): 短い本文では残り予算を吸わずピルが縮む")
    }
  }

  func testOpenPillResizesWhenTheMessageArrivesAndChanges() {
    let store = AttentionStore()
    let waiting = row(state: "waiting")
    store.apply(rows: [waiting])
    store.noteTransient(.tab(waiting), dwell: anyDwell)
    let host = NSHostingView(
      rootView: MenuBarStatusView(store: store, ui: MenuBarUIState(), phase: .open))
    host.sizingOptions = .intrinsicContentSize
    host.layoutSubtreeIfNeeded()
    let titleWidth = host.intrinsicContentSize.width

    store.apply(rows: [row(state: "waiting", message: longMessage)])
    host.layoutSubtreeIfNeeded()
    let expandedWidth = host.intrinsicContentSize.width
    XCTAssertGreaterThan(expandedWidth, titleWidth)

    store.apply(rows: [row(state: "waiting", message: shortMessage)])
    host.layoutSubtreeIfNeeded()
    XCTAssertLessThan(host.intrinsicContentSize.width, expandedWidth)
  }

  func testPillRowPlacesExactlyWhatItDeclares() {
    for (budget, fold, label) in [
      (CGFloat(400), 1.0, "予算に余る"), (CGFloat(120), 1.0, "予算が足りない"),
      (CGFloat(400), 0.5, "中間スロットが畳まれかけ"), (CGFloat(400), 0.0, "中間スロットが畳み切り"),
    ] {
      let placed = PlacementBox()
      let host = NSHostingView(
        rootView: PillRow(spacing: 6, budget: budget) {
          slotProbe(ideal: 40)
          slotProbe(ideal: 60).pillSlot(gap: 6, fold: fold)
          PlacementProbe(box: placed) { slotProbe(ideal: 200) }
        })
      let declared = host.fittingSize
      host.frame = NSRect(origin: .zero, size: declared)
      host.layoutSubtreeIfNeeded()
      XCTAssertEqual(
        placed.maxX, declared.width, accuracy: 0.5,
        "\(label): 申告した幅と最終スロットの右端が一致する（右端に空白を作らない）")
    }
  }

  func testWidthGrowsStrictlyWithOpenness() {
    let store = AttentionStore()
    store.apply(rows: [row(state: "waiting"), row(tabId: 2, state: "done")])
    store.noteTransient(.tab(row(state: "waiting", message: longMessage)), dwell: anyDwell)
    for closing in [false, true] {
      var previous: CGFloat = 0
      for openness in [0.0, 0.25, 0.5, 0.75, 1.0] {
        let phase = MenuBarArrival.Phase(openness: openness, gloss: nil, closing: closing)
        let size = fittingSize(store: store, phase: phase)
        XCTAssertGreaterThan(
          size.width, previous, "closing=\(closing) openness=\(openness): 幅は開くほど広い")
        XCTAssertLessThanOrEqual(size.height, 22, "closing=\(closing) openness=\(openness)")
        previous = size.width
      }
    }
  }

  func testCountLeavesWidthUntouchedWhileOpen() {
    func width(phase: MenuBarArrival.Phase, count: Int, message: String) -> CGFloat {
      let store = AttentionStore()
      let rows = (1...count).map { row(tabId: $0, state: "waiting") }
      store.apply(rows: rows)
      store.noteTransient(.tab(row(state: "waiting", message: message)), dwell: anyDwell)
      return fittingSize(store: store, phase: phase).width
    }
    for (label, message) in [("短文", shortMessage), ("長文（切り詰めあり）", longMessage)] {
      XCTAssertEqual(
        width(phase: .open, count: 2, message: message),
        width(phase: .open, count: 99, message: message), accuracy: 0.5,
        "\(label): 開き切りでは件数の桁が幅に出ない")
      XCTAssertLessThan(
        width(phase: .closed, count: 2, message: message),
        width(phase: .closed, count: 99, message: message),
        "\(label): 閉じ切りでは件数の桁がそのまま幅になる")
    }
  }

  func testOpeningHoldsArrivalCountAndCollapseShowsLiveCount() {
    let arriving = row(state: "waiting", message: shortMessage)
    let live = AttentionStore()
    live.noteTransient(.tab(arriving), dwell: anyDwell)
    live.apply(rows: [arriving])
    let pending = AttentionStore()
    pending.noteTransient(.tab(arriving), dwell: anyDwell)

    XCTAssertEqual(live.count, 1)
    XCTAssertEqual(pending.count, 0)
    XCTAssertEqual(
      fittingSize(store: live, phase: .open).width,
      fittingSize(store: pending, phase: .open).width, accuracy: 0.5,
      "展開中は一覧が増えても姿が動かない（数字が閃かない）")

    let collapsing = MenuBarArrival.Phase(openness: 0.02, gloss: nil, closing: true)
    XCTAssertGreaterThan(
      fittingSize(store: live, phase: collapsing).width,
      fittingSize(store: pending, phase: collapsing).width,
      "収縮側では実件数が現れる")
  }

  func testClosedTransientHasSameWidthAsCountPill() {
    let rows = [row(state: "waiting"), row(tabId: 2, state: "done")]
    let bare = AttentionStore()
    bare.apply(rows: rows)
    let withTransient = AttentionStore()
    withTransient.apply(rows: rows)
    withTransient.noteTransient(
      .tab(row(state: "waiting", message: longMessage)), dwell: anyDwell)
    XCTAssertEqual(
      fittingSize(store: withTransient, phase: .closed).width,
      fittingSize(store: bare, phase: .closed).width, accuracy: 0.5)
  }

  func testQuietStateHasNoGroundPadding() {
    XCTAssertEqual(
      fittingSize(store: AttentionStore(), phase: .closed).width, 15 + Theme.Space.hair * 2,
      accuracy: 0.5)
  }

}

private func slotProbe(ideal: CGFloat) -> some View {
  Color.clear.frame(
    minWidth: 0, idealWidth: ideal, maxWidth: ideal,
    minHeight: 0, idealHeight: 10, maxHeight: 10)
}

private final class PlacementBox: @unchecked Sendable { var maxX: CGFloat = -1 }

private struct PlacementProbe: Layout {
  let box: PlacementBox

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    subviews.first?.sizeThatFits(proposal) ?? .zero
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    box.maxX = bounds.maxX
    subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
  }
}

private let shortWS = "orbe"
private let longWS = "very-long-workspace-name-here-xxx"
private let shortMessage = "完了"
private let longMessage = "Bash の許可が必要です — bin/rails db:migrate（スキーマに 2 テーブル追加）"
