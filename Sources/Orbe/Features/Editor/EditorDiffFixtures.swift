#if DEBUG
  import AppKit
  import OrbeEditorCore
  import SwiftUI

  enum EditorDiffFixtures {
    static let original = """
      import Foundation

      /// エージェントの状態の知らせを溜めて、描画へまとめて渡す。
      final class HookBuffer {
        private var buffer = EventRing(capacity: 64)
        private let renderer: Renderer
        private let queue = DispatchQueue(label: "orbe.hooks")

        func applyEmit(_ event: AgentEvent) {
          buffer.append(event)
          renderer.notify(.hooksDidEmit)
        }

        /// 溜めた知らせの数（描画の負荷の目安）。
        var count: Int { buffer.count }

        func drain() -> [AgentEvent] {
          defer { buffer.removeAll() }
          return buffer.events.filter { !$0.isStale } // 古い知らせは捨てる——描画は最新の状態だけを見せればよく、溜まった分を順に流すと遅れて見える
        }
      }

      """

    static var edited: String {
      original.replacingOccurrences(
        of: """
            func applyEmit(_ event: AgentEvent) {
              buffer.append(event)
              renderer.notify(.hooksDidEmit)
            }

          """,
        with: """
            func emit(_ event: AgentEvent, coalesce: Bool = true) {
              queue.async { [weak self] in
                guard let self else { return }
                if coalesce, let last = self.buffer.tail, last.merges(event) {
                  self.buffer.replaceTail(with: last.merged(event))
                } else {
                  self.buffer.append(event)
                }
                self.renderer.notify(.hooksDidEmit)
              }
            }

          """,
        options: .literal)
    }

    static let added = """
      import Foundation

      /// 知らせを畳む間隔（描画の 1 コマ）。
      struct HookClock {
        let interval: Duration = .milliseconds(16)
      }
      """

    static let retired = """
      /// 旧い経路の知らせ（HookBuffer に置き換えた）。
      enum RetiredHooks {
        static func flush() {}
      }

      """

    static let design = """
      # 知らせの畳み方

      エージェントの状態の知らせは、描画の 1 コマの間に何度も届く。届いた順に全部を描くと、描画が遅れて見えるうえに、\
      途中の状態は利用者の目に留まらない。そこで、知らせは描画の前に溜め、同じ種類の知らせが続けば最後の 1 つに畳んでから、\
      まとめて渡す。

      畳むのは、同じ種類の知らせが続くときだけにする。種類の違う知らせが間に挟まったら畳まずに積む——順序を入れ替えると、\
      利用者が見る状態の移り変わりが、実際の順と食い違うからである。

        - 畳んだ知らせの数は数えておき、描画の負荷の目安として出す。数は 1 コマごとに 0 に戻し、溜まり続けていないかを\
      見張るのに使う。

      """

    static var designEdited: String {
      design.replacingOccurrences(
        of: "種類の違う知らせが間に挟まったら畳まずに積む——順序を入れ替えると、",
        with: "種類の違う知らせが間に挟まったら、そこで畳むのをやめて新しく積み始める——順序を入れ替えると、",
        options: .literal
      ).replacingOccurrences(
        of: "数は 1 コマごとに 0 に戻し、",
        with: "数はコマごとに 0 に戻し、溜めた時間とあわせて記録に残し、",
        options: .literal
      ).replacingOccurrences(
        of: "まとめて渡す。\n",
        with: "まとめて渡す。\n\n溜めている間に届いた知らせは、種類ごとに最後の 1 つだけを持つ。持つのは知らせの中身と届いた時刻で、"
          + "描画の直前に、届いた時刻の順に並べ直してから渡す。\n",
        options: .literal)
    }

    static let legacy = (0..<40).map { index in
      index % 5 == 0
        ? "  // 区画 \(index / 5): 旧い経路の互換（\"v\(index)\" の鍵で引く）"
        : "  let legacy\(index) = Table.lookup(\"v\(index)\", fallback: \(index))"
    }.joined(separator: "\n")

    @MainActor final class Scene {
      let group: TabGroup
      let directory: URL
      var pane: EditorPaneView { group.view.editor }
      var root: String { GitWorktreeRoot.normalizedPath(directory.path) }

      init(group: TabGroup, directory: URL) {
        self.group = group
        self.directory = directory
      }

      func key(_ path: String, _ kind: EditorDiff.Kind) -> EditorDiff.Key {
        EditorDiff.Key(root: root, path: path, kind: kind)
      }

      func cleanup() {
        pane.removeFromSuperview()
      }
    }

    @MainActor static func scene(queriesRoot: URL, in place: URL) throws -> Scene {
      let dir = place.appendingPathComponent(
        "orbe-editor-diff-\(UUID().uuidString)", isDirectory: true)
      try write("Sources/HookBuffer.swift", original, in: dir)
      try write("Sources/Legacy.swift", "enum Legacy {\n\(legacy)\n}\n", in: dir)
      try write("docs/notes.md", "# メモ\n\n- 知らせは描画の前に畳む\n", in: dir)
      try write("docs/design.md", design, in: dir)
      try write("Sources/RetiredHooks.swift", retired, in: dir)
      try write("Sources/RetiredTable.swift", "enum RetiredTable {\n\(legacy)\n}\n", in: dir)
      let git = try commitAll(in: dir)
      try write("Sources/HookBuffer.swift", edited, in: dir)
      try write("docs/design.md", designEdited, in: dir)
      let kept = legacy.split(separator: "\n", omittingEmptySubsequences: false)
      try write(
        "Sources/Legacy.swift",
        "enum Legacy {\n\((kept[..<10] + kept[28...]).joined(separator: "\n"))\n}\n", in: dir)
      try git(["mv", "docs/notes.md", "docs/guide.md"])
      try write("docs/guide.md", "# メモ\n\n- 知らせは描画の前に畳む\n- 古い知らせは捨てる\n", in: dir)
      try git(["add", "docs/guide.md"])
      try Data([0x89, 0x50, 0x4E, 0x47, 0xFF, 0xFE, 0x00]).write(
        to: dir.appendingPathComponent("icon.bin"))
      try git(["add", "icon.bin"])
      try write("Sources/HookClock.swift", added, in: dir)
      for retiredPath in ["Sources/RetiredHooks.swift", "Sources/RetiredTable.swift"] {
        try FileManager.default.removeItem(at: dir.appendingPathComponent(retiredPath))
      }
      try write("docs/todo.md", "# やること\n\n- 知らせの間隔を設定にする\n", in: dir)
      try git(["add", "docs/todo.md"])
      return open(dir, queriesRoot: queriesRoot)
    }

    static func write(_ path: String, _ text: String, in dir: URL) throws {
      let url = dir.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: url)
    }

    static func commitAll(in dir: URL) throws -> FixtureGit {
      let git = FixtureGit(directory: dir)
      try git(["init", "-q", "-b", "main"])
      try git(["config", "user.email", "gallery@orbe.dev"])
      try git(["config", "user.name", "gallery"])
      try git(["add", "-A"])
      try git(["commit", "-qm", "gallery"])
      return git
    }

    @MainActor static func open(_ dir: URL, queriesRoot: URL) -> Scene {
      let group = TabGroup(
        key: GitWorktreeRoot.root(of: dir.path),
        editorSurfaces: EditorSurfaces(queriesRoot: queriesRoot, language: { .ja }))
      return Scene(group: group, directory: dir)
    }
  }
#endif
