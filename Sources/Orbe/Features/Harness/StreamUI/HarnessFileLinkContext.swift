import SwiftUI

/// ファイルを開く操作と実在確認を、ストリームの行へ渡すコンテキスト。クロージャを持たないので、値が同じ間は受け取った子ビューが
/// 作り直されない。
struct HarnessFileLinkContext: Equatable {
  let model: HarnessStreamModel
  let scope: HarnessFileReferenceScope

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.model === rhs.model && lhs.scope == rhs.scope
  }

  @MainActor
  func open(_ request: HarnessFileOpenRequest) {
    model.actions.onOpenFile(request, model.resolvedCwdPath())
  }
}

/// 適用済み diff の原本と、それを開くコンテキスト。
struct HarnessDiffLink: Equatable {
  let source: HarnessDiffSource
  let files: HarnessFileLinkContext

  /// `line` は diff の新しい側の行番号（`nil` は行指定なし）。
  @MainActor
  func open(line: Int?) {
    files.open(
      HarnessFileOpenRequest(
        path: source.path,
        position: line.map { .diffLine(number: $0, newText: source.newText) }))
  }
}

/// 参照の実在を確かめ、実在したファイルを開く要求を中身へ渡す。`nil` は参照が無い・実在しない・確認前。
struct HarnessFilePresenceView<Content: View>: View {
  let reference: HarnessLocalPathReference?
  let links: HarnessFileLinkContext
  @ViewBuilder let content: (HarnessFileOpenRequest?) -> Content

  private struct Checked: Equatable {
    let key: HarnessFileReferenceKey
    let resolution: HarnessFileReferenceResolution
  }

  private struct CheckID: Equatable {
    let key: HarnessFileReferenceKey?
    let revision: UInt64
  }

  @State private var checked: Checked?

  var body: some View {
    content(openRequest)
      .task(id: CheckID(key: key, revision: links.scope.revision)) { await check() }
  }

  private var key: HarnessFileReferenceKey? {
    reference.map { HarnessFileReferenceKey(path: $0.path, scope: links.scope) }
  }

  private var store: HarnessFileReferenceStore { links.model.fileReferenceStore }

  private var isStaticPreview: Bool { links.model.previewNow != nil }

  /// 確認し直している間は、同じ参照と基準の直前の結果を使う。
  private var openRequest: HarnessFileOpenRequest? {
    guard let reference, let key else { return nil }
    let resolution =
      isStaticPreview
      ? store.resolveSync(key)
      : store.cached(key) ?? (checked?.key == key ? checked?.resolution : nil)
    return resolution?.path.map {
      HarnessFileOpenRequest(path: $0, position: reference.lines.map { .lines($0) })
    }
  }

  private func check() async {
    guard !isStaticPreview, let key else { return }
    let resolution = await store.resolve(key)
    guard !Task.isCancelled else { return }
    checked = Checked(key: key, resolution: resolution)
  }
}

/// ファイルを開く文字列。ポインタを載せている間は強調し、指カーソルを出す。
struct HarnessFileLinkText: View {
  let text: String
  /// 右クリックの「コピー」でコピーする文字列。`nil` はメニューなし。
  var copyText: String?
  let action: () -> Void

  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    if let copyText {
      button.contextMenu {
        Button(localization.string(.menuCopy)) { AppPasteboard.copy(copyText) }
      }
    } else {
      button
    }
  }

  private var button: some View {
    Button(action: action) {
      HarnessSearchableText(string: text)
        .foregroundStyle(isHovered ? Color.theme.accentBright : Color.theme.textMuted)
        .textSelection(.disabled)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .pointerStyle(.link)
    .onHover { isHovered = $0 }
  }
}

/// 実在を確かめたファイルを開く `開く ›`。どのファイルを開くかは、ツールチップの絶対パスで示す。
struct HarnessFileOpenButton: View {
  let request: HarnessFileOpenRequest
  let links: HarnessFileLinkContext
  /// 行のクリックも同じファイルを開く。読み上げの重複を避けて、ボタンを VoiceOver の対象から外す。
  let duplicatesRow: Bool

  @Environment(\.localization) private var localization

  var body: some View {
    let help = localization.format(.harnessOpenFileHelp, request.path)
    HarnessLogOpenButton { links.open(request) }
      .help(help)
      .accessibilityLabel(help)
      .accessibilityHidden(duplicatesRow)
  }
}

/// 展開できない行の全体を、実在を確かめたファイルを開くボタンにする。
struct HarnessFileOpenRowButton<Label: View>: View {
  let request: HarnessFileOpenRequest
  let links: HarnessFileLinkContext
  @ViewBuilder let label: () -> Label

  @Environment(\.localization) private var localization

  var body: some View {
    Button(action: { links.open(request) }, label: label)
      .buttonStyle(.plain)
      .accessibilityHint(localization.format(.harnessOpenFileHelp, request.path))
  }
}
