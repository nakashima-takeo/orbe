#if DEBUG
  import AppKit
  import OrbeEditorCore

  extension EditorDiffFixtures {
    static let listed: [(path: String, kind: EditorDiff.Kind)] = [
      ("Sources/HookBuffer.swift", .workingTree),
      ("docs/design.md", .workingTree),
      ("Sources/Legacy.swift", .workingTree),
      ("Sources/HookClock.swift", .workingTree),
      ("icon.bin", .staged),
    ]
  }

  extension EditorDiffFixtures.Scene {
    var listedKeys: [EditorDiff.Key] {
      EditorDiffFixtures.listed.map { key($0.path, $0.kind) }
    }

    @discardableResult
    func openList() throws -> EditorDiffList {
      group.editor.selectScreen(.changes)
      return try group.editor.showDiffList(
        .section(.changes), files: listedKeys, lead: EditorDiffFixtureLead())
    }
  }

  @MainActor
  final class EditorDiffFixtureLead: EditorDiffLead {
    var redraw: () -> Void = {}
    private static let padX: CGFloat = 18
    private static let padY: CGFloat = 16
    private static let title = NSFont.systemFont(ofSize: 15, weight: .semibold)
    private static let note = NSFont.systemFont(ofSize: 12, weight: .regular)

    func picture(width: CGFloat) -> ZonePicture {
      let titleTop = Self.padY
      let noteTop = titleTop + 24
      let line = { (text: String, font: NSFont, color: NSColor, top: CGFloat) -> ZoneElement in
        .text(
          ZoneTextLine(
            origin: CGPoint(x: Self.padX, y: top + font.ascender),
            runs: [ZoneTextRun(text, font: font, color: color)]))
      }
      return ZonePicture(
        height: noteTop + 18 + Self.padY,
        layers: [
          (
            .zero,
            ZoneLayer(elements: [
              line("試しの絵の区画", Self.title, Theme.Color.textPrimary, titleTop),
              line(
                "一覧の先頭に置く、テキスト面でない区画（PR の概要・コミットの概要が入る場所）", Self.note,
                Theme.Color.editorMuted, noteTop),
            ])
          )
        ])
    }

    func zone(_ event: ZoneEvent) {}
  }
#endif
