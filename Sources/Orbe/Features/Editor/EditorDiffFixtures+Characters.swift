#if DEBUG
  import Foundation

  extension EditorDiffFixtures {
    static let characters = """
      final class HookBuffer {
        private var buffer = EventRing(capacity: 64)
        /// 溜めた知らせの数（描画の負荷の目安）。
        var isIdle: Bool { queue.isEmpty && buffer.count == 0 }
        func applyEmit(_ event: AgentEvent) {
          buffer.append(event)
          guard let last = buffer.tail, last.merges(event) else { return }
          buffer.removeAll()
        }
        func sync() { renderer.notify(.hooksDidEmit) }
      }

      """

    static let charactersEdited = """
      final class HookBuffer {
        private var buffer = EventRing(capacity: 256)
        /// 溜めた知らせの数（描画 1 コマあたりの負荷の目安）。
        var isIdle: Bool { queue.isEmpty }
        func applyEmit(_ event: AgentEvent, coalesce: Bool = true) {
            buffer.append(event)
          guard let last = buffer.tail else { return }
          guard last.merges(event) else { return }
          renderer.notify(.hooksDidFlush)
        }
        func sync() { renderer.notify(.hooksDidFlush) }
      }

      """

    private static let designRewritten = design.replacingOccurrences(
      of: "間に挟まったら畳まずに積む", with: "間に入って途切れたら、そこで畳むのをやめて新しく積み始める")

    private static func policy(capacity: Int, interval: Int, accepts: String) -> String {
      """
      /// 知らせを束ねる決まり。
      struct HookPolicy {
        /// 溜める知らせの上限。
        let capacity = \(capacity)

        /// 束ねる間隔。
        let interval: Duration = .milliseconds(\(interval))

        func accepts(_ event: AgentEvent) -> Bool { \(accepts) }
      }

      """
    }

    @MainActor static func charactersScene(queriesRoot: URL, in place: URL) throws -> Scene {
      let dir = place.appendingPathComponent(
        "orbe-editor-diff-characters-\(UUID().uuidString)", isDirectory: true)
      try write("Sources/HookBuffer.swift", characters, in: dir)
      try write(
        "Sources/HookPolicy.swift",
        policy(capacity: 64, interval: 16, accepts: "!event.isStale"), in: dir)
      try write("docs/design.md", design, in: dir)
      let git = try commitAll(in: dir)
      try write(
        "Sources/HookPolicy.swift",
        policy(capacity: 128, interval: 33, accepts: "!event.isStale"), in: dir)
      try git(["add", "Sources/HookPolicy.swift"])
      try write(
        "Sources/HookPolicy.swift",
        policy(capacity: 256, interval: 33, accepts: "!event.isStale && event.isVisible"), in: dir)
      try write("Sources/HookBuffer.swift", charactersEdited, in: dir)
      try write("docs/design.md", designRewritten, in: dir)
      return open(dir, queriesRoot: queriesRoot)
    }
  }
#endif
