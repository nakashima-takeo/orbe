#if DEBUG
  import AppKit
  import OrbeEditorCore

  /// diff の flow fixture の一覧——同じリポジトリの Changes の画面の変更（作業ツリーの書き換え・長い行の Markdown・削除の多い
  /// 区間・未追跡の新しいファイル・ステージしたバイナリ）を、先頭に試しの絵の区画を置いた差分の並びにする。PR の fixture
  /// （`PrFixtures`）では、先頭に概要の絵の区画を置いた PR の全変更ファイルの一覧にする。区分をまたぐファイルと試しの絵の区画の
  /// 一覧を、flow と試しの場で出して確かめるためのもの。
  extension EditorDiffFixtures {
    /// 一覧の区画にするファイル（並びの順）。
    static let listed: [(path: String, kind: EditorDiff.Kind)] = [
      ("Sources/HookBuffer.swift", .workingTree),
      ("docs/design.md", .workingTree),
      ("Sources/Legacy.swift", .workingTree),
      ("Sources/HookClock.swift", .workingTree),
      ("icon.bin", .staged),
    ]
  }

  extension EditorDiffFixtures.Scene {
    /// 一覧の区画にするファイルのキー（並びの順）。
    var listedKeys: [EditorDiff.Key] {
      EditorDiffFixtures.listed.map { key($0.path, $0.kind) }
    }

    /// Changes の画面を選び、先頭に試しの絵の区画を置いた一覧を開く。
    @discardableResult
    func openList() throws -> EditorDiffList {
      group.editor.selectScreen(.changes)
      return try group.editor.showDiffList(
        .section(.changes), files: listedKeys, lead: EditorDiffFixtureLead())
    }
  }

  extension PrFixtures.Scene {
    /// PR の画面を選び、先頭に概要の絵の区画を置いた、PR の全変更ファイルの一覧を開く（変更ファイルが無ければ概要だけ）。
    /// PR の中身が読めていなければ nil。
    @discardableResult
    func openOverviewList() throws -> EditorDiffList? {
      guard let state = panel.state, let content = state.content else { return nil }
      let session = group.editor
      session.selectScreen(.pullRequest)
      let keys = content.files.map {
        EditorDiff.Key(root: panel.root, path: $0.path, kind: .pullRequest(state))
      }
      let lead = PrOverviewZone(panel: panel, state: state, language: session.surfaces.language)
      let list = try session.makeDiffList(.files, lead: lead, files: keys)
      session.setSingle(list, on: .pullRequest)
      session.onChange?()
      return list
    }
  }

  /// 一覧の先頭の試しの絵の区画——題と添え書きの 2 行（PR の概要などの絵の区画が入る場所）。
  @MainActor
  final class EditorDiffFixtureLead: SurfaceZone {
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
