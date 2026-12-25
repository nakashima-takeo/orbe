#if DEBUG
  import Foundation

  /// 変わった字の範囲を確かめる flow fixture。作業ツリーだけで書き換えたファイル・ステージした後にもう一度書き換えたファイル・
  /// 長い行の Markdown を持つリポジトリ。
  extension EditorDiffFixtures {
    /// 対になる行の書き換え（数の書き換え・語の追加・語の書き換え・コメント・字下げだけ・行の分割・残る字の少ない語の削除・
    /// 記号だけの行への引数の追加）と、対にならない書き換えと、対の行の上と間で行を足したり消したりした区間を持つ断片。
    static let characters = """
      final class HookBuffer {
        private var buffer = EventRing(capacity: 64)
        /// 溜めた知らせの数（描画の負荷の目安）。
        var isIdle: Bool { queue.isEmpty && buffer.count == 0 }
        func adopt(from other: HookBuffer) {
          guard !other.queue.isEmpty else { return }
          let wasIdle = isIdle
          queue.append(contentsOf: other.queue)
          other.queue.removeAll()
        }
        func applyEmit(_ event: AgentEvent) {
          buffer.append(event)
          guard let last = buffer.tail, last.merges(event) else { return }
          buffer.removeAll()
        }
        func sync() { renderer.notify(.hooksDidEmit) }
        func reload(_ screen: HookScreen) {
          switch screen {
          case .list, .assignmentModelPicker: break
          case .detail:
            renderer.draw(
              [
                buffer.tail, queue.first,
              ],
              reason: .reload)
          }
        }
      }

      """

    static let charactersEdited = """
      final class HookBuffer {
        private var buffer = EventRing(capacity: 256)
        /// 溜めた知らせの数（描画 1 コマあたりの負荷の目安）。
        var isIdle: Bool { queue.isEmpty }
        func adopt(from other: HookBuffer) {
          other.flushPending()
          guard !other.buffer.isEmpty else { return }
          buffer.append(contentsOf: other.buffer)
          renderer.setNeedsDisplay()
          other.buffer.removeAll()
        }
        func applyEmit(_ event: AgentEvent, coalesce: Bool = true) {
            buffer.append(event)
          guard let last = buffer.tail else { return }
          guard last.merges(event) else { return }
          renderer.notify(.hooksDidFlush)
        }
        func sync() { renderer.notify(.hooksDidFlush) }
        func reload(_ screen: HookScreen) {
          switch screen {
          case .list: break
          case .detail:
            renderer.draw(
              [
                buffer.tail, queue.first,
              ], limit: 64,
              reason: .reload)
          }
        }
      }

      """

    /// `design` の段落を、折り返しの境をまたいで書き換えたもの。
    private static let designRewritten = design.replacingOccurrences(
      of: "間に挟まったら畳まずに積む", with: "間に入って途切れたら、そこで畳むのをやめて新しく積み始める")

    /// 3 層の断片。`limits`（上限の行の列）は index と作業ツリーの両方、`interval` は index だけ、`accepts` は作業ツリーだけで
    /// 書き換える。
    private static func policy(limits: [String], interval: Int, accepts: String) -> String {
      """
      /// 知らせを束ねる決まり。
      struct HookPolicy {
        /// 溜める知らせの上限。
        \(limits.joined(separator: "\n  "))

        /// 束ねる間隔。
        let interval: Duration = .milliseconds(\(interval))

        func accepts(_ event: AgentEvent) -> Bool { \(accepts) }
      }

      """
    }

    /// リポジトリは `place` の下に作る。git が失敗すれば投げる（→ `FixtureGit`）。
    @MainActor static func charactersScene(queriesRoot: URL, in place: URL) throws -> Scene {
      let dir = place.appendingPathComponent(
        "orbe-editor-diff-characters-\(UUID().uuidString)", isDirectory: true)
      try write("Sources/HookBuffer.swift", characters, in: dir)
      try write(
        "Sources/HookPolicy.swift",
        policy(limits: ["let capacity = 64"], interval: 16, accepts: "!event.isStale"), in: dir)
      try write("docs/design.md", design, in: dir)
      let git = try commitAll(in: dir)
      try write(
        "Sources/HookPolicy.swift",
        policy(
          limits: ["let reserve = 8", "let capacity = 128"], interval: 33,
          accepts: "!event.isStale"), in: dir)
      try git(["add", "Sources/HookPolicy.swift"])
      try write(
        "Sources/HookPolicy.swift",
        policy(
          limits: ["let reserve = 8", "let burst = 16", "let capacity = 256"], interval: 33,
          accepts: "!event.isStale && event.isVisible"), in: dir)
      try write("Sources/HookBuffer.swift", charactersEdited, in: dir)
      try write("docs/design.md", designRewritten, in: dir)
      return open(dir, queriesRoot: queriesRoot)
    }
  }
#endif
