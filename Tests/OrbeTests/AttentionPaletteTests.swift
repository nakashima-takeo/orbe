import OrbeJobCore
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class AttentionPaletteTests: PaletteCardWindowTestCase {

  private func row(_ tabId: Int, at offset: TimeInterval) -> AttentionRow {
    AttentionRow(
      source: .tab(tabId), workspaceName: "ws\(tabId)", title: "tab", state: "waiting",
      message: nil, stateChangedAt: Date().addingTimeInterval(offset))
  }

  func testSelectionFollowsTabWhenRowsShift() {
    let model = AttentionPaletteModel()
    model.setRows([row(1, at: -10), row(2, at: -20)])
    model.render.selected = 1

    model.setRows([row(3, at: 0), row(1, at: -10), row(2, at: -20)])
    XCTAssertEqual(model.render.selected, 2, "選択は index でなくタブ 2 に追随する")

    var focused: AttentionRow.Source?
    model.onFocusRow = { focused = $0.source }
    model.activate()
    XCTAssertEqual(focused, .tab(2), "↵ は選んだままのタブへ飛ぶ")
  }

  func testSelectionClampsWhenSelectedTabDisappears() {
    let model = AttentionPaletteModel()
    model.setRows([row(1, at: -10), row(2, at: -20), row(3, at: -30)])
    model.render.selected = 2

    model.setRows([row(1, at: -10)])
    XCTAssertEqual(model.render.selected, 0)
  }

  func testRestoreKeepsPointerModality() {
    let model = AttentionPaletteModel()
    model.setRows([row(1, at: -10), row(2, at: -20)])
    model.render.inputModality = .pointer
    model.render.hoverSelect(1)

    model.setRows([row(3, at: 0), row(1, at: -10), row(2, at: -20)])
    XCTAssertEqual(model.render.inputModality, .pointer, "裏の差し替えで .keyboard へ戻さない")
    model.render.hoverSelect(0)
    XCTAssertEqual(model.render.selected, 0, "ホバー追従が生きたまま")

    model.setRows([row(1, at: -10), row(2, at: -20)])
    XCTAssertEqual(model.render.inputModality, .pointer, "選んだ行が消えても .keyboard へ戻さない")
  }

  private nonisolated static let workspace = UUID()

  private func job(
    _ id: String, _ state: JobState = .idle, in workspace: UUID = workspace
  ) -> ListedJob {
    ListedJob(key: JobKey(workspace: workspace, id: id), name: id, state: state)
  }

  private func waiting(_ id: String) -> ListedJob {
    job(
      id,
      .waiting(
        ConversationWait(
          conversation: UUID(), run: UUID(), job: JobKey(workspace: Self.workspace, id: id),
          name: id, notify: .onFailure, since: Date())))
  }

  private final class Jobs {
    var listed: [ListedJob] = []
    var reads = 0
  }

  private func palette(_ jobs: Jobs) -> AttentionPaletteModel {
    let model = AttentionPaletteModel(localization: LocalizationStore(language: .ja))
    model.readJobSummary = { JobSummary(jobs.listed.map(\.state)) }
    model.readJobs = {
      jobs.reads += 1
      return jobs.listed
    }
    return model
  }

  private func show(_ model: AttentionPaletteModel) -> NSWindow {
    enableSwiftUIAccessibility()
    let size = NSSize(width: 560, height: 500)
    let card = PaletteCard(model: model.render, maxHeight: size.height)
      .frame(width: size.width, height: size.height, alignment: .top)
    let window = host(NSHostingView(rootView: card), size: size)
    placeOffscreen(window)
    return window
  }

  private func point(of text: String, in window: NSWindow) throws -> NSPoint {
    let node = try XCTUnwrap(
      accessibilityNodes(in: window).first { $0.stringValue == text || $0.title == text })
    return window.convertPoint(fromScreen: NSPoint(x: node.frame.midX, y: node.frame.midY))
  }

  func testAPressedRowDoesNotOpenTheOneThatTakesItsPlace() throws {
    let model = AttentionPaletteModel()
    model.setRows([row(1, at: 0), row(2, at: -10), row(3, at: -20)])
    var opened: [AttentionRow.Source] = []
    model.onFocusRow = { opened.append($0.source) }
    let window = show(model)
    let second = try point(of: "ws2", in: window)
    deliverClick(at: second, in: window) { flush(window) }
    XCTAssertEqual(opened, [.tab(2)], "前提: 行が変わらなければ、押した行が開く")

    opened = []
    deliverClick(at: second, in: window) {
      model.setRows([row(2, at: -10), row(3, at: -20)])
      flush(window)
    }
    XCTAssertEqual(opened, [], "押した行と違うタブへ移った")
    click(second, in: window)
    XCTAssertEqual(opened, [.tab(3)], "前提: 押した位置に、別の行が来ている")
  }

  func testAPressedJobDoesNotOpenTheOneThatTakesItsPlace() throws {
    let jobs = Jobs()
    jobs.listed = [job("first"), job("second"), job("third")]
    let model = palette(jobs)
    model.reloadJobs()
    openJobs(model)
    var opened: [String] = []
    model.onOpenJob = { opened.append($0.key.id) }
    let window = show(model)
    let second = try point(of: "second", in: window)
    deliverClick(at: second, in: window) {
      jobs.listed.removeFirst()
      model.reloadJobs()
      flush(window)
    }
    XCTAssertEqual(opened, [], "押した行と違うジョブを開いた")
    click(second, in: window)
    XCTAssertEqual(opened, ["third"], "前提: 押した位置に、別の行が来ている")
  }

  private func hints(_ model: AttentionPaletteModel) -> [String] {
    model.render.hintKeys.map { "\($0.key) \($0.label)" }
  }

  private func openJobs(_ model: AttentionPaletteModel) {
    model.render.selected = model.render.rows.count - 1
    model.activate()
  }

  func testTheJobsRowIsReachedByMovingAndSelectedWhenNothingElseCanBe() {
    let jobs = Jobs()
    jobs.listed = [job("a")]
    let model = palette(jobs)
    model.reloadJobs()
    XCTAssertEqual(model.render.selected, 1, "対応するものが無いので、ジョブの行を選ぶ")
    XCTAssertEqual(hints(model), ["↵ ジョブの一覧へ", "↑↓ 選択", "esc 閉じる"])

    let listed = palette(jobs)
    listed.setRows([row(1, at: -10), row(2, at: -20)])
    listed.reloadJobs()
    XCTAssertEqual(listed.render.selected, 0)
    XCTAssertEqual(hints(listed), ["↵ そのタブへ移動", "↑↓ 選択", "esc 閉じる"])
    listed.render.onDown()
    listed.render.onDown()
    XCTAssertEqual(listed.render.pinnedRowIndex, listed.render.selected)
    XCTAssertEqual(hints(listed).first, "↵ ジョブの一覧へ")
    XCTAssertEqual(jobs.reads, 0, "一覧を開くまで、ジョブごとの内容は読まない")

    listed.setRows([row(3, at: 0), row(1, at: -10), row(2, at: -20)])
    XCTAssertEqual(listed.render.selected, 3, "ジョブの行を選んだまま")
    jobs.listed = []
    listed.reloadJobs()
    XCTAssertNil(listed.render.pinnedRowIndex)
    XCTAssertEqual(listed.render.selected, 2)
  }

  func testLosingTheSelectedRowStaysAmongTheRows() {
    let jobs = Jobs()
    jobs.listed = [job("a")]
    let model = palette(jobs)
    model.setRows([row(1, at: -10), row(2, at: -20)])
    model.reloadJobs()
    model.render.selected = 1

    model.setRows([row(1, at: -10)])
    XCTAssertEqual(model.render.selected, 0, "ジョブの行へは移らない")

    model.render.inputModality = .pointer
    model.setRows([])
    XCTAssertEqual(model.render.selected, model.render.pinnedRowIndex)
    XCTAssertEqual(model.render.inputModality, .pointer)
  }

  func testTheJobsOpenAndCloseInPlace() {
    let jobs = Jobs()
    jobs.listed = [waiting("w"), job("a")]
    let model = palette(jobs)
    var isDismissed = false
    model.onDismiss = { isDismissed = true }
    model.setRows([row(1, at: -10)])
    model.reloadJobs()
    XCTAssertFalse(model.render.onRight(), "対応するものの行からは入らない")
    model.render.onLeft()
    XCTAssertEqual(model.render.breadcrumb, "attention")

    model.render.selected = 1
    XCTAssertTrue(model.render.onRight())
    XCTAssertEqual(model.render.breadcrumb, "‹ ジョブ")
    XCTAssertTrue(model.render.headerPills.isEmpty)
    XCTAssertEqual(model.render.rows.map(\.label), ["w", "a"])
    XCTAssertEqual(model.render.selected, 0)
    XCTAssertEqual(hints(model), ["↵ 会話を開いて答える", "↑↓ 選択", "esc 戻る"])
    model.render.onDown()
    XCTAssertEqual(hints(model), ["↵ AI に聞く", "↑↓ 選択", "esc 戻る"])
    XCTAssertFalse(model.render.onRight())

    var opened: [String] = []
    model.onOpenJob = { opened.append($0.key.id) }
    model.activate()
    XCTAssertEqual(opened, ["a"])

    for back in [model.render.onLeft, model.render.onEscape] {
      openJobs(model)
      XCTAssertEqual(model.render.breadcrumb, "‹ ジョブ")
      back()
      XCTAssertEqual(model.render.breadcrumb, "attention")
      XCTAssertEqual(model.render.selected, model.render.pinnedRowIndex, "入った行に戻る")
      XCTAssertFalse(isDismissed)
    }
    model.render.onEscape()
    XCTAssertTrue(isDismissed)
  }

  func testTheSelectionFollowsTheJobWhileTheListChanges() {
    let jobs = Jobs()
    let namesake = job("b", in: UUID())
    jobs.listed = [job("a"), job("b"), job("c")]
    let model = palette(jobs)
    model.reloadJobs()
    openJobs(model)
    model.render.selected = 1

    jobs.listed = [namesake, job("a"), job("b"), job("c")]
    model.reloadJobs()
    XCTAssertEqual(model.render.selected, 2, "ほかの workspace にある同じ ID のジョブへ移った")
    jobs.listed = [waiting("b"), job("a"), job("c")]
    model.reloadJobs()
    XCTAssertEqual(model.render.selected, 0)
    XCTAssertEqual(hints(model).first, "↵ 会話を開いて答える", "選んだ行の状態が変われば、案内も変わる")

    model.setRows([row(1, at: 0), row(2, at: -10)])
    XCTAssertEqual(model.render.rows.map(\.label), ["b", "a", "c"], "対応するものの変化で、画面は変わらない")
    XCTAssertEqual(model.render.selected, 0)

    model.render.selected = 2
    jobs.listed = [waiting("b"), job("a")]
    model.reloadJobs()
    XCTAssertEqual(model.render.selected, 1, "無くなったジョブの近くに残る")

    model.render.inputModality = .pointer
    jobs.listed = []
    model.reloadJobs()
    XCTAssertEqual(model.render.breadcrumb, "attention", "ジョブが無くなれば、対応するものの一覧へ戻る")
    XCTAssertEqual(model.render.rows.map(\.label), ["ws1 › tab", "ws2 › tab"])
    XCTAssertEqual(model.render.selected, 0, "パレットを開いた直後と同じ行を選ぶ")
    XCTAssertEqual(model.render.inputModality, .pointer, "一覧へ戻っても .keyboard へ戻さない")
  }
}
