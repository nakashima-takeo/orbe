import SwiftUI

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

struct HarnessDiffLink: Equatable {
  let source: HarnessDiffSource
  let files: HarnessFileLinkContext

  @MainActor
  func open(line number: Int?) {
    open(at: number.map { .pointed(line($0)) })
  }

  @MainActor
  func open(suggestedLine number: Int?) {
    open(at: number.map { .suggested(line($0)) })
  }

  private func line(_ number: Int) -> HarnessFileOpenRequest.Line {
    .diff(number: number, newText: source.newText)
  }

  @MainActor
  private func open(at position: HarnessFileOpenRequest.Position?) {
    files.open(HarnessFileOpenRequest(path: source.path, position: position))
  }
}

private struct HarnessFileLinksKey: EnvironmentKey {
  static let defaultValue: HarnessFileLinkContext? = nil
}

extension EnvironmentValues {
  var harnessFileLinks: HarnessFileLinkContext? {
    get { self[HarnessFileLinksKey.self] }
    set { self[HarnessFileLinksKey.self] = newValue }
  }
}

struct HarnessFileReferenceReader<Content: View>: View {
  let paths: [String]
  let links: HarnessFileLinkContext?
  @ViewBuilder let content: ([String: String]) -> Content

  private struct CheckID: Equatable {
    let keys: [HarnessFileReferenceKey]
    let revision: UInt64
  }

  @State private var checked: [HarnessFileReferenceKey: HarnessFileReferenceResolution] = [:]

  var body: some View {
    content(resolvedPaths)
      .task(id: checkID) { await check() }
  }

  private var checkID: CheckID? {
    guard let links, !paths.isEmpty else { return nil }
    return CheckID(
      keys: paths.map { HarnessFileReferenceKey(path: $0, scope: links.scope) },
      revision: links.scope.revision)
  }

  private var resolvedPaths: [String: String] {
    guard let links else { return [:] }
    let store = links.model.fileReferenceStore
    let isStaticPreview = links.model.previewNow != nil
    var result: [String: String] = [:]
    for path in paths {
      let key = HarnessFileReferenceKey(path: path, scope: links.scope)
      let resolution =
        isStaticPreview ? store.resolveSync(key) : checked[key] ?? store.latest(key)
      result[path] = resolution?.path
    }
    return result
  }

  private func check() async {
    guard let links, let checkID, links.model.previewNow == nil else { return }
    var next: [HarnessFileReferenceKey: HarnessFileReferenceResolution] = [:]
    for key in checkID.keys {
      next[key] = await links.model.fileReferenceStore.resolve(key)
      guard !Task.isCancelled else { return }
    }
    checked = next
  }
}

struct HarnessFilePresenceView<Content: View>: View {
  let reference: HarnessLocalPathReference?
  let links: HarnessFileLinkContext
  @ViewBuilder let content: (HarnessFileOpenRequest?) -> Content

  var body: some View {
    HarnessFileReferenceReader(paths: reference.map { [$0.path] } ?? [], links: links) { resolved in
      content(openRequest(in: resolved))
    }
  }

  private func openRequest(in resolved: [String: String]) -> HarnessFileOpenRequest? {
    guard let reference, let path = resolved[reference.path] else { return nil }
    return HarnessFileOpenRequest(path: path, position: reference.position)
  }
}

struct HarnessFileLinkText: View {
  let text: String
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

struct HarnessFileOpenButton: View {
  let request: HarnessFileOpenRequest
  let links: HarnessFileLinkContext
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
