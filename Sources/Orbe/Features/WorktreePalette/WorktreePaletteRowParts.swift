import SwiftUI

// worktree パレットの一覧と一覧の場所で使う小さな部品（スケルトン行・注記・札・グリフ）。

/// 初回ロード中のプレースホルダ行（非対話・静的グレー）。寸法は一覧の行の envelope に一致させ、先頭グリフ列と
/// 名前の位置を、面の色のトークンで塗った小さな角丸の矩形で表す。`barWidth` を行ごとに変えて均一ブロックに見せない。
struct WorktreePaletteSkeletonRow: View {
  /// 待機中に並べる名前バー幅（行ごとに変え均一ブロックに見せない・要素数＝行数）。
  /// **一覧の初回ロードと、掃除の画面の分類待ちが共有する**——同じ「まだ何も分かっていない」を別の並びで描かない。
  static let widths: [CGFloat] = [260, 200, 300, 170, 240, 190, 220]

  let barWidth: CGFloat

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      RoundedRectangle(cornerRadius: Theme.Radius.sm)
        .fill(Color.theme.surface2)
        .frame(width: 10, height: 10)
        .frame(width: 14)
      RoundedRectangle(cornerRadius: Theme.Radius.sm)
        .fill(Color.theme.surface2)
        .frame(width: barWidth, height: 10)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 10)
    .frame(minHeight: WorktreePaletteRowFrame<EmptyView, EmptyView>.minHeight)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// 見出しの下や一覧の空きに出す注記。
struct WorktreePaletteEmptyNote: View {
  let text: String

  var body: some View {
    Text(text)
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .lineLimit(1)
      .truncationMode(.tail)
      .padding(.leading, 14 + Theme.Space.step)
      .padding(.horizontal, 10)
      .padding(.vertical, Theme.Space.hair)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// タグの色の役割。
enum WorktreePaletteTagTone {
  case accent, plain, success, working, waiting, danger

  var foreground: Color {
    switch self {
    case .accent: Color.theme.accentPrimary
    case .plain: Color.theme.textSecondary
    case .success: Color.theme.success
    case .working: Color.theme.stateWorking
    case .waiting: Color.theme.stateWaiting
    case .danger: Color.theme.danger
    }
  }

  var fill: Color {
    switch self {
    case .accent: Color.theme.tintAccent
    case .plain: Color.theme.plainPillFill
    case .success: Color.theme.tintSuccess
    case .working: Color.theme.tintWorking
    case .waiting: Color.theme.tintWaiting
    case .danger: Color.theme.tintRed
    }
  }
}

/// 行の右のタグ（小さいピル）。
struct WorktreePaletteTag: View {
  let text: String
  let tone: WorktreePaletteTagTone

  var body: some View {
    Text(text)
      .font(Font.theme.sectionLabel)
      .foregroundStyle(tone.foreground)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
      .background(Capsule().fill(tone.fill))
  }
}

/// 一覧の行・左レールの項目の先頭グリフ。
struct WorktreePaletteGlyph: View {
  let kind: MarkGlyphKind
  let color: Color
  var width: CGFloat = 11

  var body: some View {
    MarkGlyph(kind: kind, width: width, color: color).frame(width: 14, height: 14)
  }
}
