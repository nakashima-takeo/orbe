import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ヘルプに載るハーネスのキーの flow。一覧（検索・カテゴリ・キー絞り込み）の文言と並び、試し押しのハイライトと点灯、
/// カードが最小幅になる窓での文字の収まりを、日英で撮る。
extension DesignFlowSnapshotTests {
  func testHelpHarnessShortcuts() throws {
    for language in [Language.ja, .en] {
      try captureHelp(language, size: NSSize(width: 920, height: 720), suffix: "") { shots in
        try shots.capture("top")
        try shots.captureSearch()
        try shots.captureCategory(.helpCatAgents, "agents")
        try shots.captureCategory(.helpCatViewEdit, "view_edit")
        try shots.captureCategory(.helpCatGeneral, "general")
        guard language == .ja else { return }
        try shots.captureTrialPresses()
        shots.stage.model.query = ""
        shots.stage.model.fkey = "opt"
        try shots.capture("key_filter_option")
      }
      try captureHelp(language, size: NSSize(width: 640, height: 600), suffix: "_small") { shots in
        try shots.captureSearch()
        try shots.captureCategory(.helpCatGeneral, "general")
      }
    }
  }

  private func captureHelp(
    _ language: Language, size: NSSize, suffix: String, _ body: (HelpShots) throws -> Void
  ) throws {
    let stage = HelpOverlayStage(language: language, size: size)
    defer { stage.tearDown() }
    try body(
      HelpShots(
        stage: stage, language: language, dir: previewDir("flows"),
        prefix: "help_harness_shortcuts_\(language.rawValue)\(suffix)"))
  }
}

/// 1 枚の窓を保ったまま、状態を変えて撮る。
@MainActor
private final class HelpShots {
  let stage: HelpOverlayStage
  private let language: Language
  private let dir: URL
  private let prefix: String
  private var index = 0

  init(stage: HelpOverlayStage, language: Language, dir: URL, prefix: String) {
    self.stage = stage
    self.language = language
    self.dir = dir
    self.prefix = prefix
  }

  func captureSearch() throws {
    stage.model.category = .top
    stage.model.query = language == .ja ? "ハーネス" : "Harness"
    try captureToEnd("search")
  }

  func captureCategory(_ title: L10nKey, _ label: String) throws {
    stage.model.query = ""
    stage.model.category = .group(title)
    try captureToEnd(label)
  }

  func captureTrialPresses() throws {
    stage.model.category = .top
    stage.model.query = "ハーネス"
    pause()
    let strokes: [(String, HelpOverlayStage.Stroke)] = [
      ("option_up", .optionUp), ("command_option_up", .commandOptionUp), ("control_o", .controlO),
    ]
    for (label, stroke) in strokes {
      stage.press(stroke)
      try capture("press_\(label)")
      stage.release(stroke)
    }
  }

  func capture(_ label: String) throws {
    pause()
    let target = try XCTUnwrap(stage.window.contentView)
    let rep = try XCTUnwrap(target.bitmapImageRepForCachingDisplay(in: target.bounds))
    target.cacheDisplay(in: target.bounds, to: rep)
    let file = dir.appendingPathComponent(
      String(format: "%@_%02d_%@.png", prefix, index, label))
    index += 1
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
    print("[flow] wrote \(file.path)")
  }

  /// 一覧の先頭を撮り、下に続きがあれば末尾も撮る。
  private func captureToEnd(_ label: String) throws {
    pause()
    let scroll = try XCTUnwrap(scrollView(in: stage.window.contentView), "一覧のスクロールビュー")
    let overflow = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
    scrollTo(0, in: scroll)
    try capture(label)
    guard overflow > 0 else { return }
    scrollTo(overflow, in: scroll)
    try capture("\(label)_end")
    scrollTo(0, in: scroll)
  }

  private func scrollTo(_ y: CGFloat, in scroll: NSScrollView) {
    scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  private func scrollView(in view: NSView?) -> NSScrollView? {
    guard let view else { return nil }
    if let scroll = view as? NSScrollView { return scroll }
    return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
  }

  private func pause() {
    stage.settle()
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    stage.settle()
  }
}
