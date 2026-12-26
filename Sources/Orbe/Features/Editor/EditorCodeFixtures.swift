#if DEBUG
  import AppKit
  import OrbeEditorCore
  import SwiftUI

  enum EditorCodeFixtures {
    static let sample = """
      import Foundation

      /// 行頭オフセット（UTF-16）の索引。行は `\\n` で区切る。
      /// 数え方は tree-sitter と同じ: https://tree-sitter.github.io/tree-sitter/using-parsers
      public struct LineIndex: Equatable, Sendable {
        private var starts: [Int]

        public init(text: String) {
          starts = [0] + Self.lineStarts(in: text, base: 0)
        }

        public var lineCount: Int { starts.count }

        /// オフセットが属する行と、行頭からの距離。
        public func point(at offset: Int) -> (row: Int, column: Int) {
          let row = rowIndex(containing: offset)  // 二分探索
          return (row, offset - starts[row])
        }

        private static func lineStarts(in text: String, base: Int) -> [Int] {
          var result: [Int] = []
          var offset = base
          for unit in text.utf16 {
            offset += 1
            if unit == 0x0A { result.append(offset) }
          }
          return result
        }

        public mutating func apply(_ edit: TextEdit, replacement: String) {
          let removedEnd = NSMaxRange(edit.range)
          let delta = edit.replacementLength - edit.range.length
          let firstAffected = starts.firstIndex { $0 > edit.range.location } ?? starts.count
          let firstKept = starts.firstIndex { $0 > removedEnd } ?? starts.count
          let inserted = Self.lineStarts(in: replacement, base: edit.range.location)
          let tail = starts[firstKept...].map { $0 + delta }
          starts.replaceSubrange(firstAffected..., with: inserted + tail)
        }
      }

      """

    static let tabbed = """
      package main

      import "fmt"

      func main() {
      \tfor i := 0; i < 3; i++ {
      \t\tif i%2 == 0 {
      \t\t\tfmt.Println("even", i, "https://go.dev/doc/effective_go#for", "continues on the next segment")

      \t\t\tcontinue
      \t\t}
      \t\tfmt.Println("odd", i)
      \t}
      }

      """

    static let long = (1...8).map {
      sample.replacingOccurrences(of: "LineIndex", with: "LineIndex\($0)", options: .literal)
    }.joined(separator: "\n")

    static var longEdited: String {
      long
        .replacingOccurrences(
          of: "struct LineIndex4:", with: "struct LineIndex4Modified:", options: .literal
        )
        .replacingOccurrences(
          of: "  public var lineCount: Int { starts.count }\n",
          with: """
              public var lineCount: Int { starts.count }
              public var isEmpty: Bool { lineCount == 1 }

            """,
          options: .literal)
    }

    static var edited: String {
      sample
        .replacingOccurrences(
          of: "  private var starts: [Int]\n\n",
          with: "  private var starts: [Int]\n",
          options: .literal
        )
        .replacingOccurrences(
          of: "  public var lineCount: Int { starts.count }\n",
          with: """
              public var lineCount: Int { starts.count }

              public var isEmpty: Bool { lineCount == 1 }

            """,
          options: .literal
        )
        .replacingOccurrences(
          of: "    let row = rowIndex(containing: offset)  // 二分探索\n",
          with: "    let row = rowIndex(containing: offset)  // 二分探索で行を引く\n",
          options: .literal
        )
        .replacingOccurrences(
          of: "    return (row, offset - starts[row])\n",
          with: "    return (row, offset - starts[row])  \n",
          options: .literal)
    }

    @MainActor final class Scene {
      let group: TabGroup
      let document: EditorDocument
      let directory: URL
      var pane: EditorPaneView { group.view.editor }

      init(group: TabGroup, document: EditorDocument, directory: URL) {
        self.group = group
        self.document = document
        self.directory = directory
      }

      var isReady: Bool { document.baseline != nil && document.waitUntilCaughtUp(timeout: 0) }

      var view: some View { CodePane(pane: pane) }

      func cleanup() {
        pane.removeFromSuperview()
      }
    }

    @MainActor static func scene(queriesRoot: URL, in place: URL) throws -> Scene {
      let dir = place.appendingPathComponent(
        "orbe-editor-code-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let url = dir.appendingPathComponent("LineIndex.swift")
      try Data(sample.utf8).write(to: url)
      try Data(tabbed.utf8).write(to: dir.appendingPathComponent("main.go"))
      let longURL = dir.appendingPathComponent("Long.swift")
      try Data(long.utf8).write(to: longURL)
      let git = FixtureGit(directory: dir)
      try git(["init", "-q", "-b", "main"])
      try git(["config", "user.email", "gallery@orbe.dev"])
      try git(["config", "user.name", "gallery"])
      try git(["add", "-A"])
      try git(["commit", "-qm", "gallery"])
      try Data(edited.utf8).write(to: url)
      try Data(longEdited.utf8).write(to: longURL)
      let group = TabGroup(
        key: GitWorktreeRoot.root(of: dir.path),
        editorSurfaces: EditorSurfaces(queriesRoot: queriesRoot, language: { .ja }))
      group.editor.selectScreen(.files)
      let document = try group.editor.open(url, as: .pinned)
      return Scene(group: group, document: document, directory: dir)
    }

    private struct CodePane: NSViewRepresentable {
      let pane: EditorPaneView

      func makeNSView(context: Context) -> EditorPaneView { pane }

      func updateNSView(_ view: EditorPaneView, context: Context) {}
    }
  }

  #Preview("EditorCodeView") {
    (try? EditorCodeFixtures.scene(
      queriesRoot: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/debug"),
      // swiftlint:disable:next test_scratch_harness
      in: FileManager.default.temporaryDirectory
    ))?.view.frame(width: 1000, height: 480)
  }
#endif
