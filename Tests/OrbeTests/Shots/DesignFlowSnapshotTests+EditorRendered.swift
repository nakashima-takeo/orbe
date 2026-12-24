import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 整形表示の flow。`editor_rendered` は本文の姿・横にはみ出す表とコード・コード表示への切り替え・検索中・リンクのホバーを、
/// `editor_rendered_remote` は読み込んでいない外部の画像の枠と、狭い幅の姿と、枠のホバーを、`editor_rendered_svg` は透明な所の
/// ある絵・本体より大きい絵・出せない SVG を、`editor_rendered_bar` は今の文書への操作のボタンの名前と、仮の文書の札と検索の欄が
/// 並ぶ姿・狭い幅の姿を撮る。
extension DesignFlowSnapshotTests {
  func testEditorRendered() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let stage = try RenderedStage(size: NSSize(width: 1100, height: 760))
    defer { stage.tearDown() }
    let dir = previewDir("flows")
    func capture(_ index: Int, _ label: String) throws {
      try stage.capture("editor_rendered", index, label, dir: dir)
    }

    try capture(0, "top")
    try stage.run("OrbeView.goTo('リストとタスク')")
    try capture(1, "lists")
    try stage.run("OrbeView.goTo('横に長い表とコード')")
    try capture(2, "wide")
    try stage.run("OrbeView.goTo('画像')")
    try capture(3, "images")

    let url = stage.directory.appendingPathComponent("guide.md").resolvingSymlinksInPath()
    stage.group.editor.setForm(.code, of: url)
    try capture(4, "code")
    stage.group.editor.setForm(.rendered, of: url)
    try capture(5, "back")

    try stage.run("OrbeView.goTo('top')")
    stage.pane.showSearch()
    let field = try XCTUnwrap(stage.pane.findField.model)
    field.needle = "整形表示"
    field.onNeedleChange?(field.needle)
    pumpMain(until: { (field.matchTotal ?? 0) > 1 }, "件数が届く")
    field.onNext?()
    try capture(6, "find")
    stage.pane.closeSearch()

    try stage.hover("a[data-link^='https']")
    try capture(7, "link_hover")
  }

  func testEditorRenderedRemote() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let stage = try RenderedStage(size: NSSize(width: 1000, height: 760))
    defer { stage.tearDown() }
    let dir = previewDir("flows")
    try stage.open("remote.md", RenderedStage.remote)
    try stage.capture("editor_rendered_remote", 0, "wide", dir: dir)
    try stage.hover("a .held")
    try stage.capture("editor_rendered_remote", 1, "hover", dir: dir)
    stage.pane.clearHoveredLink()
    stage.resize(to: NSSize(width: 440, height: 1100))
    try stage.capture("editor_rendered_remote", 2, "narrow", dir: dir)
  }

  func testEditorRenderedSvg() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let stage = try RenderedStage(size: NSSize(width: 900, height: 600))
    defer { stage.tearDown() }
    let dir = previewDir("flows")
    func cross(_ color: String) -> String {
      """
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2">
        <path d="M4 4l16 16M20 4 4 20"/>
      </svg>
      """
    }
    let samples = [
      ("black", cross("#000000")), ("white", cross("#ffffff")), ("gray", cross("#6b7280")),
      (
        "large",
        """
        <svg xmlns="http://www.w3.org/2000/svg" width="4000" height="1000">
          <rect width="4000" height="1000" fill="#f4f1fb"/>
          <circle cx="500" cy="500" r="440" fill="#6d43d8"/>
          <rect x="1200" y="120" width="2600" height="760" rx="60" fill="none" stroke="#1f7a4d" stroke-width="24"/>
        </svg>
        """
      ),
      ("unavailable", #"<svg xmlns="http://www.w3.org/2000/svg"><rect></svg>"#),
    ]
    for (index, (name, text)) in samples.enumerated() {
      try stage.open("\(name).svg", text)
      try stage.capture("editor_rendered_svg", index, name, dir: dir)
    }
  }

  func testEditorRenderedBar() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let stage = try RenderedStage(size: NSSize(width: 1000, height: 220))
    defer { stage.tearDown() }
    let dir = previewDir("flows")
    func capture(_ index: Int, _ label: String) throws {
      try stage.capture("editor_rendered_bar", index, label, dir: dir)
    }
    func resize(to width: Int) {
      stage.resize(to: NSSize(width: width, height: 220))
    }

    try capture(0, "rendered")
    let url = stage.directory.appendingPathComponent("guide.md").resolvingSymlinksInPath()
    stage.group.editor.setForm(.code, of: url)
    try capture(1, "code")

    stage.group.editor.close([url])
    try stage.group.editor.open(url, as: .preview)
    stage.settle()
    stage.pane.showSearch()
    stage.pane.findField.model?.needle = "整形"
    stage.pane.finder?.setNeedle("整形")
    for (index, width) in [1000, 720, 600, 520, 440].enumerated() {
      resize(to: width)
      try capture(2 + index, "preview_find_\(width)")
    }

    stage.pane.closeSearch()
    let page = try stage.open("index.html", "<!doctype html>\n<h1>見出し</h1>\n")
    for (index, width) in [1000, 440].enumerated() {
      resize(to: width)
      try capture(7 + index, "html_\(width)")
    }
    page.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "<!-- 注記 -->\n")
    for (index, width) in [1000, 440].enumerated() {
      resize(to: width)
      try capture(9 + index, "html_unsaved_\(width)")
    }
  }
}
