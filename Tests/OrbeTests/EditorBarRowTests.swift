import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class EditorBarRowTests: OrbeTestCase {
  private final class Frames {
    var byName: [String: CGRect] = [:]
    var actions: [UUID: CGRect] = [:]
  }

  private final class Presses {
    var count = 0
  }

  @Observable final class Shown {
    var title: String? = "コミット"
  }

  private struct Hosted {
    let host: NSView
    let frames: Frames

    @MainActor func width(_ width: CGFloat) {
      host.window?.setContentSize(NSSize(width: width, height: Theme.Layout.editorBar))
      host.frame = NSRect(x: 0, y: 0, width: width, height: Theme.Layout.editorBar)
      host.layoutSubtreeIfNeeded()
      nextTurn()
    }

    @MainActor subscript(name: String) -> CGRect { frames.byName[name] ?? .null }
  }

  private func host<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> Hosted {
    let frames = Frames()
    let host = NSHostingView(
      rootView: EditorBarRow(content: content)
        .environment(\.editorBarActionFrame) { id, frame in
          frames.byName["action"] = frame
          frames.actions[id] = frame
        }
        .onPreferenceChange(ProbeFrames.self) { frames.byName.merge($0) { $1 } }
        .environment(\.localization, LocalizationStore(language: .ja)))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: Theme.Layout.editorBar),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    holdUntilTestEnds(window)
    return Hosted(host: host, frames: frames)
  }

  func testTheActionButtonStaysAtTheTrailingEdgeAfterTheOtherPartsYield() {
    let leadWidth: CGFloat = 100
    let hosted = host {
      Color.clear.frame(width: leadWidth).probe("lead")
      Color.clear.frame(width: 200).probe("chip").editorBarPart(drops: .chip)
      Color.clear.frame(width: 150).probe("hint").editorBarPart(.trailing, drops: .hint)
      EditorBarActionButton(
        title: "コミット", help: "コミット", action: {},
        detail: { Text("ステージ済み +125 −3") })
    }
    func trailingEdge(_ width: CGFloat) -> CGFloat { width - 12 }

    hosted.width(2000)
    XCTAssertEqual(hosted["action"].maxX, trailingEdge(2000), accuracy: 1, "広ければ右端")
    XCTAssertLessThan(hosted["chip"].maxX, trailingEdge(2000), "広ければ札は行の中")
    XCTAssertLessThan(hosted["hint"].maxX, hosted["action"].minX, "広ければ案内はボタンの左")
    let wide = hosted["action"].width

    hosted.width(50)
    let narrow = hosted["action"].width
    XCTAssertLessThan(narrow, wide, "狭ければ添え書きを譲る")
    XCTAssertGreaterThan(narrow, 0)
    let lead = Theme.Layout.editorBarActionLead
    XCTAssertEqual(
      hosted["action"].minX, hosted["lead"].maxX + 6 + 6 + lead, accuracy: 1,
      "落とさない部品が行に収まらなければ、ボタンは左の部品に続く（部品の間隔と、左寄せと右寄せの間の隙間）")
    XCTAssertGreaterThan(hosted["action"].maxX, trailingEdge(50), "右端で切れる")

    let tight = 8 + leadWidth + 6 + lead + narrow + 6 + 10 + 12
    hosted.width(tight)
    XCTAssertEqual(hosted["action"].maxX, trailingEdge(tight), accuracy: 1, "札が落ちてもボタンは右端")
    XCTAssertEqual(hosted["action"].width, narrow, accuracy: 1)
    XCTAssertGreaterThanOrEqual(hosted["chip"].minX, trailingEdge(tight), "落とした札は行の枠の外")
    XCTAssertGreaterThanOrEqual(hosted["hint"].minX, trailingEdge(tight), "落とした案内は行の枠の外")
  }

  func testAPartKeepsItsViewWhileTheBarWidthChanges() throws {
    let counter = ProbeField.Counter()
    let hosted = host {
      ProbeField(counter: counter)
        .frame(minWidth: 180, idealWidth: 290, maxWidth: 290)
        .editorBarPart(grows: .findField)
      Color.clear.frame(width: 150).editorBarPart(.trailing, drops: .hint)
    }
    hosted.width(1000)
    let field = try XCTUnwrap(counter.made.first)

    hosted.width(300)
    hosted.width(1000)
    XCTAssertEqual(counter.made.count, 1, "作り直されない")
    XCTAssertTrue(field.window === hosted.host.window, "同じ view が窓に残る")
  }

  func testADroppedChipTakesNoPressUntilItIsBackInTheRow() throws {
    let presses = Presses()
    let hosted = host {
      Color.clear.frame(width: 250)
      EditorBarChip(
        help: "ブランチを選ぶ", action: { presses.count += 1 },
        content: { Text("feat/editor-overlay") }
      )
      .probe("chip")
      .editorBarPart(drops: .chip)
    }
    let window = try XCTUnwrap(hosted.host.window)
    placeOffscreen(window)
    let narrow: CGFloat = 280
    func pressTheTrailingEdge() throws {
      try click(hosted.host, at: NSPoint(x: narrow - 3, y: Theme.Layout.editorBar / 2))
      flush(window)
    }

    hosted.width(narrow)
    XCTAssertGreaterThanOrEqual(hosted["chip"].minX, narrow - 12, "前提: 札は行の枠の外")
    XCTAssertLessThan(hosted["chip"].minX, narrow - 3, "前提: 押す点は、落とした札の上")
    try pressTheTrailingEdge()
    XCTAssertEqual(presses.count, 0, "落とした札は押下を受けない")

    hosted.width(800)
    let chip = hosted["chip"]
    try click(hosted.host, at: NSPoint(x: chip.midX, y: chip.midY))
    flush(window)
    XCTAssertEqual(presses.count, 1, "行の枠の中に戻れば押せる")

    hosted.width(narrow)
    try pressTheTrailingEdge()
    XCTAssertEqual(presses.count, 1, "また落ちれば押下を受けない")
  }

  func testAChipKeptInTheRightHalfOfTheRowTakesPresses() throws {
    let chipPresses = Presses()
    let syncPresses = Presses()
    let hosted = host {
      Color.clear.frame(width: 500)
      EditorBarChip(
        help: "ブランチを選ぶ", action: { chipPresses.count += 1 }, content: { Text("main") }
      )
      .fixedSize()
      .probe("chip")
      .editorBarPart(drops: .chip)
      EditorBarChip(help: "同期", action: { syncPresses.count += 1 }, content: { Text("同期") })
        .fixedSize()
        .probe("sync")
    }
    let window = try XCTUnwrap(hosted.host.window)
    placeOffscreen(window)
    let width: CGFloat = 900
    hosted.width(width)
    func press(_ frame: CGRect) throws {
      try click(hosted.host, at: NSPoint(x: frame.midX, y: frame.midY))
      flush(window)
    }

    let chip = hosted["chip"]
    XCTAssertGreaterThan(chip.minX, width / 2, "前提: 札は行の右半分")
    try press(hosted["sync"])
    XCTAssertEqual(syncPresses.count, 1, "前提: 行の右半分の、落とさない札には押下が届く")
    try press(chip)
    XCTAssertEqual(chipPresses.count, 1, "行の右半分に残った、落とせる札も押せる")
  }

  func testActionButtonsReportTheirFramesAndThatTheyAreGone() throws {
    let shown = Shown()
    let hosted = host {
      if let title = shown.title {
        EditorBarActionButton(title: title, help: title, action: {}).id(title)
      }
    }
    let window = try XCTUnwrap(hosted.host.window)
    hosted.width(600)
    XCTAssertEqual(hosted.frames.actions.count, 1)
    let commit = hosted.frames.actions.keys.first

    shown.title = "レビュー"
    flush(window)
    pumpMain(
      until: { hosted.frames.actions.count == 1 && hosted.frames.actions.keys.first != commit },
      "入れ替わったボタンの枠だけが残る")

    shown.title = nil
    flush(window)
    pumpMain(until: { hosted.frames.actions.isEmpty }, "ボタンが無くなれば、枠も無くなる")
  }

  private func width<V: View>(_ view: V, _ proposed: CGFloat) -> CGFloat {
    NSHostingController(rootView: view)
      .sizeThatFits(in: NSSize(width: proposed, height: Theme.Layout.editorBar)).width
  }

  func testTheNameDoesNotNarrowPastItsFirstCharacterAndAnEllipsis() {
    let font = Font.theme.editorItemButtonName
    let name = EditorReadableName("AppShell.swift") { Text($0).font(font) }
    let floor = width(Text("A…").font(font).fixedSize(), .infinity)
    let full = width(Text("AppShell.swift").font(font).fixedSize(), .infinity)

    XCTAssertEqual(width(name, 0), floor, accuracy: 0.5, "下限より狭い幅では、下限の幅")
    XCTAssertEqual(width(name, full), full, accuracy: 0.5, "収まれば全体")
  }

  func testAtTheFloorTheNameIsDrawnAsItsFirstCharacterAndAnEllipsis() throws {
    let font = Font.theme.editorItemButtonName
    let floor = width(Text("A…").font(font).fixedSize(), .infinity)
    let name = try drawn(EditorReadableName("AppShell.swift") { Text($0).font(font) }, width: floor)
    let expected = try drawn(Text("A…").font(font).fixedSize(), width: floor)

    XCTAssertNotEqual(
      expected, try drawn(Text("…").font(font).fixedSize(), width: floor),
      "前提: 描いた姿で、字の違いが見分けられる")
    XCTAssertEqual(name, expected, "先頭の字と「…」")
  }

  func testATailTruncatedNameStopsAtItsReadableFloor() throws {
    let font = Font.theme.editorBarChip
    let branch = "feat/editor-overlay"
    func name(_ truncation: EditorNameTruncation) -> some View {
      EditorReadableName(branch, prefixLength: 4, truncation: truncation) { Text($0).font(font) }
    }
    let floor = width(Text("feat…").font(font).fixedSize(), .infinity)
    let between = (floor + width(Text(branch).font(font).fixedSize(), .infinity)) / 2

    XCTAssertNotEqual(
      try drawn(name(.tail), width: between), try drawn(name(.middle), width: between),
      "幅が在る間は、中ほどを省く名前とは違う姿")
    XCTAssertEqual(
      try drawn(name(.tail), width: floor),
      try drawn(Text("feat…").font(font).fixedSize(), width: floor), "下限の幅では、先頭の 4 字と「…」")
  }

  private func drawn<V: View>(_ view: V, width: CGFloat) throws -> Data {
    let host = NSHostingView(
      rootView: view.frame(width: width, height: Theme.Layout.editorBar, alignment: .leading))
    host.frame = NSRect(x: 0, y: 0, width: width, height: Theme.Layout.editorBar)
    host.appearance = NSAppearance(named: .darkAqua)
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    holdUntilTestEnds(window)
    host.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    return try XCTUnwrap(rep.tiffRepresentation)
  }

  func testTheFloorFollowsTheGivenPrefixLengthUpToTheWholeName() {
    let font = Font.theme.editorBarChip
    let branch = EditorReadableName("feat/editor-overlay", prefixLength: 4) { Text($0).font(font) }
    let short = EditorReadableName("ab", prefixLength: 4) { Text($0).font(font) }

    XCTAssertEqual(
      width(branch, 0), width(Text("feat…").font(font).fixedSize(), .infinity), accuracy: 0.5,
      "先頭の 4 字と「…」")
    XCTAssertEqual(
      width(short, 0), width(Text("ab").font(font).fixedSize(), .infinity), accuracy: 0.5,
      "下限は名前の全体の幅を越えない")
  }
}

private struct ProbeFrames: PreferenceKey {
  static let defaultValue: [String: CGRect] = [:]

  static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
    value.merge(nextValue()) { $1 }
  }
}

extension View {
  fileprivate func probe(_ name: String) -> some View {
    background(
      GeometryReader { geometry in
        Color.clear.preference(
          key: ProbeFrames.self, value: [name: geometry.frame(in: .named(EditorBarRoot.space))])
      })
  }
}

private struct ProbeField: NSViewRepresentable {
  final class Counter {
    var made: [NSView] = []
  }

  let counter: Counter

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    counter.made.append(view)
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {}
}
