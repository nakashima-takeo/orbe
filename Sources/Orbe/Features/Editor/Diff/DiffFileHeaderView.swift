import AppKit
import SwiftUI

/// 差分のファイルの見出し（デザインの見本の `.fh`）の SwiftUI ルート。本体が diff の間、本体の上端に出る。左から、（PR だけ）
/// 確認済みのチェック・ファイルのアイコン・パス（フォルダは頭から省く）・（新しい側の文書に印があれば）印の丸・状態の字・
/// 追加と削除の行数・区切り線・（PR だけ）「確認済みにする」と札 v・「ファイルを開く」。出すものは、pane が写した `subject` と、
/// 一覧の持ち主（ソース管理パネルの状態・PR ごとの状態）を読んで、`DiffFileHeader` が導く。行数は見出しだけが読む（上のバーの
/// 今の項目と共有する `subject` には載せない）。器の中の別 root なので環境は明示注入する。
struct DiffFileHeaderRoot: View {
  /// pane が写す、本体の diff の値。
  struct Subject: Equatable {
    let key: EditorDiff.Key
    /// diff が新しい側に文書を使っている。
    let usesDocument: Bool
    /// 新しい側の文書の印。
    let mark: EditorItemListRow.Mark
  }

  let localization: LocalizationStore
  var subject: Subject?
  /// 行数を出す（表示できない diff では偽）。
  var showsLineCounts = false
  /// Changes の状態の字と「ファイルを開く」を押せるかの持ち主（根が替われば pane が root ごと作り直す）。
  let scm: ScmPanel
  var openFile: () -> Void = {}
  var toggleViewed: () -> Void = {}

  var body: some View {
    Group {
      if let subject {
        DiffFileHeaderBar(
          header: subject.header(scm: scm),
          lineCounts: showsLineCounts ? subject.lineCounts(scm: scm) : nil,
          isPullRequest: subject.key.kind.isPullRequest, openFile: openFile,
          toggleViewed: toggleViewed)
      }
    }
    // 本体が見出しの最小の幅より狭いときは、左端を揃えて右で切れる（中央に寄せると、左の列の側へはみ出す）。
    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .environment(\.localization, localization)
  }
}

extension DiffFileHeaderRoot.Subject {
  /// この diff のファイルの見出しの値。一覧の持ち主（Changes はソース管理パネルの状態 `scm`、PR は diff が持つ PR ごとの
  /// 状態）から読む。見出しと、上のバーの今のファイルのボタンが、同じ値を使う。
  @MainActor func header(scm: ScmPanel) -> DiffFileHeader {
    DiffFileHeader(key, facts: facts(scm: scm), mark: mark)
  }

  /// この diff のファイルの追加と削除の行数（git と GitHub が数えた値）。Changes は根のサービスがディスクと index について
  /// 数えた値（ソース管理パネルの状態から引く）、PR は PR の中身の変更ファイルの値。まだ数えていなければ nil。
  @MainActor func lineCounts(scm: ScmPanel) -> GitLineCounts? {
    switch key.kind {
    case .workingTree, .staged: scm.lineCounts(of: key)
    case .pullRequest(let state): state.changedFiles.lineCounts(of: key.path)
    }
  }

  @MainActor private func facts(scm: ScmPanel) -> DiffFileHeader.Facts {
    switch key.kind {
    case .workingTree, .staged:
      return .changes(scm.file(of: key), usesDocument: usesDocument)
    case .pullRequest(let state):
      return .pullRequest(
        state.changedFiles.change(of: key.path), isViewed: state.isViewed(key.path))
    }
  }
}

/// 見出しの帯（高さ 32）と、その下の影。
private struct DiffFileHeaderBar: View {
  let header: DiffFileHeader
  let lineCounts: GitLineCounts?
  let isPullRequest: Bool
  let openFile: () -> Void
  let toggleViewed: () -> Void
  @Environment(\.localization) private var l10n
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      row
        .frame(height: Theme.Layout.editorDiffHeader - Theme.Stroke.hairline)
        .background(Color.theme.surfaceInk.opacity(Theme.Opacity.editorDiffHeaderGround))
      Rectangle().fill(EditorInk(scheme).hairline(Theme.Opacity.editorDiffHeaderLine))
        .frame(height: Theme.Stroke.hairline)
      DiffFileHeaderShadow()
    }
  }

  private var row: some View {
    HStack(spacing: Theme.Layout.editorDiffHeaderGap) {
      if let viewed = header.viewed {
        EditorViewedCheck(isOn: viewed, action: toggleViewed)
      }
      FileIconView(name: header.name, size: Theme.Layout.editorDiffHeaderFileIcon)
      path
      if let dot = EditorMarkDot(header.mark, size: Theme.Layout.editorDiffHeaderDot) {
        dot.padding(.leading, -2)
      }
      if let badge = header.badge {
        Text(badge.label)
          .font(Font.theme.editorDiffHeaderBadge)
          .foregroundStyle(badge.color)
          .frame(width: Theme.Layout.editorDiffHeaderBadge)
      }
      if let lineCounts, lineCounts.added > 0 || lineCounts.deleted > 0 {
        DiffFileHeaderLines(counts: lineCounts)
      }
      Rectangle().fill(EditorInk(scheme).hairline(Theme.Opacity.editorDiffHeaderDivider))
        .frame(width: Theme.Stroke.hairline, height: Theme.Layout.editorDiffHeaderDivider)
        .padding(.horizontal, Theme.Layout.editorDiffHeaderDividerInset)
      if let viewed = header.viewed {
        EditorTextButton(
          title: l10n.string(viewed ? .editorPrUnmarkViewed : .editorPrMarkViewed),
          key: .text("v"), action: toggleViewed)
      }
      EditorTextButton(
        title: l10n.string(.editorScmOpenFile), glyph: EditorGlyphs.openFile,
        isEnabled: header.canOpenFile, action: openFile)
      Spacer(minLength: 0)
    }
    .padding(
      .leading,
      isPullRequest
        ? Theme.Layout.editorDiffHeaderLeadingPullRequest : Theme.Layout.editorDiffHeaderLeading
    )
    .padding(.trailing, Theme.Layout.editorDiffHeaderTrailing)
  }

  /// パス（mono 12）。フォルダは editor.muted で、収まらなければ頭から省く。ファイル名は semibold・text.primary で省かない。
  private var path: some View {
    HStack(spacing: 0) {
      Text(header.folder)
        .foregroundStyle(Color.theme.editorMuted)
        .truncationMode(.head)
      Text(header.name)
        .font(Font.theme.editorDiffHeaderName)
        .foregroundStyle(Color.theme.textPrimary)
        .fixedSize()
    }
    .font(Font.theme.editorDiffHeaderPath)
    .lineLimit(1)
  }
}

/// 追加と削除の行数（見本の `.stt`）: `+追加`（diffAdded）と `−削除`（diffRemoved）。0 の側は出さない。
private struct DiffFileHeaderLines: View {
  let counts: GitLineCounts

  var body: some View {
    HStack(spacing: Theme.Space.note) {
      if counts.added > 0 {
        Text("+\(counts.added.formatted())").foregroundStyle(Color.theme.diffAdded)
      }
      if counts.deleted > 0 {
        Text("−\(counts.deleted.formatted())").foregroundStyle(Color.theme.diffRemoved)
      }
    }
    .font(Font.theme.editorDiffHeaderLines)
    .fixedSize()
  }
}

/// 見出しの下の影（デザインの見本の `0 6px 14px -8px rgba(0,0,0,.55)`）。見本の影は、帯より 8 ずつ内側の矩形を 6 下げて 14
/// ぼかしたもの。そのうち帯の下にはみ出す裾（帯の下端から 14）を、縦の階調で描く。階調の濃さは、ぼかしの濃さの落ち方に沿わせる。
/// 下の面の上端に掛かるだけで、押下は受けない（host が素通しする）。
private struct DiffFileHeaderShadow: View {
  /// 帯の下端からの距離（裾の高さに対する割合）と、その位置の影の濃さ。
  private static let stops: [(location: CGFloat, alpha: Double)] = [
    (0, 0.213), (3 / 14, 0.131), (6 / 14, 0.070), (9 / 14, 0.032), (12 / 14, 0.0125), (1, 0),
  ]

  var body: some View {
    LinearGradient(
      stops: Self.stops.map { .init(color: Color.black.opacity($0.alpha), location: $0.location) },
      startPoint: .top, endPoint: .bottom
    )
    .frame(height: Theme.Layout.editorDiffHeaderShadow)
    .allowsHitTesting(false)
  }
}

/// 確認済みのチェック（14 角。PR のパネルの行のチェックと同じ姿——付いていれば地 accent にレ点、付いていなければ沈んだ地に枠）。
/// 押すと切り替える。押してもフォーカスを求めない。
struct EditorViewedCheck: View {
  let isOn: Bool
  let action: () -> Void
  @Environment(\.localization) private var l10n
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let size = Theme.Layout.editorPrCheckbox
    ZStack {
      RoundedRectangle(cornerRadius: 3)
        .fill(isOn ? Color.theme.accentPrimary : EditorInk(scheme).sunk(0.25))
      if isOn {
        EditorGlyphView(
          glyph: EditorGlyphs.checkboxCheck, size: 10, color: Color.theme.accentCheckStroke)
      } else {
        RoundedRectangle(cornerRadius: 2.5)
          .strokeBorder(EditorInk(scheme).hairline(0.22), lineWidth: 1)
      }
    }
    .frame(width: size, height: size)
    .contentShape(Rectangle().inset(by: -3))
    .onTapGesture(perform: action)
    .help(label)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
    .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
  }

  private var label: String { l10n.string(isOn ? .editorPrUnmarkViewed : .editorPrMarkViewed) }
}

/// 見出しの host。押してもフォーカスを取らない（上のバーと同じ）。帯の下の影の範囲は押下を素通しして、下の面へ届ける。
final class DiffFileHeaderHost: NSHostingView<DiffFileHeaderRoot> {
  override var acceptsFirstResponder: Bool { false }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    guard local.y < Theme.Layout.editorDiffHeader else { return nil }
    return super.hitTest(point)
  }
}

extension EditorDiff.Kind {
  var isPullRequest: Bool {
    if case .pullRequest = self { return true }
    return false
  }
}

#if DEBUG
  enum DiffFileHeaderFixtures {
    /// 見出しを、面の地（bgBase）の上に並べる——Changes の状態の字 M・A・U・C（未保存の丸・ディスクが変わったの丸・印なし）と
    /// 追加と削除の行数（両方・追加だけ・削除だけ・桁の多い数・まだ数えていない姿と両方 0 の姿）、押せない「ファイルを開く」、
    /// 狭い幅で頭から省いたパス、PR の確認済みの前と後。gallery が dark / light を撮る。
    @MainActor static func gallery() -> some View {
      VStack(alignment: .leading, spacing: 8) {
        bar(
          changes("Sources/Orbe/Features/Editor/ChangesStream.swift", .modified), lines: (8, 6),
          mark: .unsaved)
        bar(
          changes("Sources/Orbe/Features/Editor/EditorSession.swift", .modified), lines: (6, 2),
          mark: .diskChanged)
        bar(changes("Sources/Orbe/Features/Editor/EditorOverlay.swift", .added), lines: (118, 0))
        bar(changes("docs/spec/editor/faces.md", .untracked), lines: (1_204, 0))
        bar(changes("Sources/Orbe/App/AppShell.swift", .conflicted))
        bar(changes("Sources/Orbe/App/AppShell.swift", .modified), lines: (0, 0))
        bar(
          changes("Sources/Orbe/Terminal/Retired.swift", .modified, opens: false), lines: (0, 84))
        bar(
          changes(
            "Sources/Orbe/Features/Editor/PullRequest/Comments/PrCommentLayer.swift", .modified),
          lines: (12, 3)
        )
        .frame(width: 420)
        bar(
          pullRequest("Sources/Orbe/Terminal/RenderBatcher.swift", .added, viewed: false),
          lines: (96, 0), pr: true)
        bar(
          pullRequest("Sources/Orbe/Terminal/RenderBatcher.swift", .added, viewed: true),
          lines: (96, 0), pr: true)
        bar(
          pullRequest("Sources/Orbe/Terminal/Old.swift", .deleted, viewed: false), lines: (0, 84),
          pr: true)
      }
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase)
      .environment(\.localization, LocalizationStore(language: .ja))
    }

    private static func changes(
      _ path: String, _ badge: GitStatus.Badge, opens: Bool = true
    ) -> (EditorDiff.Key, DiffFileHeader.Facts) {
      let file = ScmChanges.File(
        row: GitStatus.Row(path: path, originalPath: nil), badge: badge, opensAsFile: opens,
        discardMovesToTrash: false)
      return (
        EditorDiff.Key(root: "/r", path: path, kind: .workingTree),
        .changes(file, usesDocument: opens)
      )
    }

    private static func pullRequest(
      _ path: String, _ change: GitHubPullRequestContent.Change, viewed: Bool
    ) -> (EditorDiff.Key, DiffFileHeader.Facts) {
      (
        EditorDiff.Key(root: "/r", path: path, kind: .workingTree),
        .pullRequest(change, isViewed: viewed)
      )
    }

    @MainActor private static func bar(
      _ subject: (EditorDiff.Key, DiffFileHeader.Facts), lines: (Int, Int)? = nil,
      mark: EditorItemListRow.Mark = .none, pr: Bool = false
    ) -> some View {
      DiffFileHeaderBar(
        header: DiffFileHeader(subject.0, facts: subject.1, mark: mark),
        lineCounts: lines.map { GitLineCounts(added: $0.0, deleted: $0.1) }, isPullRequest: pr,
        openFile: {}, toggleViewed: {}
      )
      .frame(height: Theme.Layout.editorDiffHeader + Theme.Layout.editorDiffHeaderShadow)
    }
  }

  #Preview("DiffFileHeader") {
    DiffFileHeaderFixtures.gallery().frame(width: 820, height: 600)
  }
#endif
