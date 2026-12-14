import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// diff のテストの窓・面・並びの待ち方。
extension EditorDiffTests {
  /// テストの言語——面に描く文言とエディターの chrome の文言の両方の言語（製品では両方ともエディターの言語の設定を引く）。
  static let language = Language.ja

  /// 根のタブを窓に載せる。タブ（連とセッション）は、製品で workspace が持つのと同じく、このテストがテストの終わりまで持つ——
  /// pane は連が生きている間だけ本体を見せるので、呼び手がタブを捨てても diff と文書の持ち主が残る。
  /// 窓の幅は `width`。左の列は開いているので、既定の 900 なら diff はインライン、`sideWidth` なら並列で出る。面の見え方は
  /// `style`。
  func tab(
    width: CGFloat = 900, height: CGFloat = 400,
    style: @escaping @MainActor () -> TextSurfaceStyle = EditorStyle.make
  ) -> (WorkspaceTab, NSWindow) {
    let surfaces = EditorSurfaces(queriesRoot: nil, language: { Self.language }, style: style)
    let tab = WorkspaceTab.alone(cwd: repo.root, editorSurfaces: surfaces)
    let window = hostEditor(tab, width: width, height: height)
    tab.group.view.editor.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: Self.language),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    addTeardownBlock { withExtendedLifetime(tab) {} }
    return (tab, window)
  }

  /// 左の列を既定の幅で開いて、本体の幅がちょうど並列の境の値になる窓の幅。
  static let sideWidth =
    Theme.Layout.editorDiffSideWidth + Theme.Layout.editorSidebar + Theme.Stroke.hairline

  /// 窓の幅を `width` にして配置する（本体の幅が変わり、見せ方が決まり直す）。
  func resize(_ window: NSWindow, width: CGFloat) {
    window.setContentSize(NSSize(width: width, height: window.frame.height))
    window.contentView?.layoutSubtreeIfNeeded()
  }

  /// pane が区分の中身の差し替えに本体を合わせる（区分を移ったファイルの個別を開き直す・変更が無くなったら閉じる）のを止める。
  /// 開いた diff 自体が index と作業ツリーに追従するのを、区分を移る操作のまま確かめるテストが使う。
  func detachBodyFromChanges(_ tab: WorkspaceTab) {
    tab.group.view.editor.scm.onChangesDidApply = { _, _ in }
  }

  func id(_ path: String, _ kind: EditorDiff.Kind) -> EditorDiff.Key {
    EditorDiff.Key(root: repo.root, path: path, kind: kind)
  }

  func engine(_ surface: (any TextSurface)?) throws -> MetalTextSurface {
    try XCTUnwrap(surface as? MetalTextSurface)
  }

  /// diff の畳みを全部開く（畳みを主題にしないテストが、畳まない並びで位置を確かめる）。
  func openAllFolds(_ diff: EditorDiff) {
    diff.openFolds(diff.folding.placed.map(\.old))
  }

  /// 面 `surface` に、文書の行 `line` が見えているか（畳んだ行は見えていない）。
  func shows(_ surface: MetalTextSurface, line: Int) -> Bool {
    surface.flush()
    return surface.viewport.lines.contains { $0.contains(line) }
  }

  /// 見せている diff の並びが `ready` を満たすまで待つ。
  func waitRows(
    _ diff: EditorDiff, _ message: String, file: StaticString = #filePath, line: UInt = #line,
    _ ready: (RowLayout) -> Bool
  ) {
    pumpMain(
      until: {
        guard let surface = diff.newSurface as? MetalTextSurface else { return false }
        return diff.content == .ready && ready(surface.rows)
      }, message, file: file, line: line)
  }

  func removedLines(_ rows: RowLayout) -> [Int] {
    rows.contents.flatMap { content -> [Int] in
      guard case .lines(let lines) = content else { return [] }
      return lines.compactMap(\.line)
    }
  }
}

extension EditorDiff {
  /// diff の根のサービス（テストの略記。出どころが握っている間は同じもの）。
  var files: RootFiles { RootFiles.shared(for: id.root) }
  /// 根のサービスの知らせを受ける出どころ（テストの略記。作業ツリーとステージ済み）。
  var rootObserver: RootFilesObserver? { source as? RootFilesObserver }
  /// 作業ツリー diff の出どころ（テストの略記）。
  var workingTree: EditorDiffWorkingTree? { source as? EditorDiffWorkingTree }
}
