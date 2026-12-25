import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  static let language = Language.ja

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

  static let sideWidth =
    Theme.Layout.editorDiffSideWidth + Theme.Layout.editorSidebar + Theme.Stroke.hairline

  func resize(_ window: NSWindow, width: CGFloat) {
    window.setContentSize(NSSize(width: width, height: window.frame.height))
    window.contentView?.layoutSubtreeIfNeeded()
  }

  func detachBodyFromChanges(_ tab: WorkspaceTab) {
    tab.group.view.editor.scm.onChangesDidApply = { _, _ in }
  }

  func id(_ path: String, _ kind: EditorDiff.Kind) -> EditorDiff.Key {
    EditorDiff.Key(root: repo.root, path: path, kind: kind)
  }

  func engine(_ surface: (any TextSurface)?) throws -> MetalTextSurface {
    try XCTUnwrap(surface as? MetalTextSurface)
  }

  func openAllFolds(_ diff: EditorDiff) {
    diff.openFolds(diff.folding.placed.map(\.old))
  }

  func shows(_ surface: MetalTextSurface, line: Int) -> Bool {
    surface.flush()
    return surface.viewport.lines.contains { $0.contains(line) }
  }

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
  var files: RootFiles { RootFiles.shared(for: id.root) }
  var rootObserver: RootFilesObserver? { source as? RootFilesObserver }
  var workingTree: EditorDiffWorkingTree? { source as? EditorDiffWorkingTree }
}
