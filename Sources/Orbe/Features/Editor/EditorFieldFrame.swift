import AppKit
import SwiftUI

struct EditorFieldFrame<Content: View, Accessory: View>: View {
  let height: CGFloat
  let isFocused: Bool
  @ViewBuilder let content: () -> Content
  @ViewBuilder let accessory: () -> Accessory
  @State private var focusTarget = EditorFieldFocusTarget()

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.editorFieldRadius)
    HStack(spacing: Theme.Layout.editorFieldGap) {
      EditorGlyphView(
        glyph: EditorGlyphs.magnifier, size: Theme.Layout.editorFieldGlyph,
        color: Color.theme.editorMuted)
      content()
        .frame(maxWidth: .infinity, alignment: .leading)
      accessory()
    }
    .padding(.leading, Theme.Layout.editorFieldPadLeading)
    .padding(.trailing, Theme.Layout.editorFieldPadTrailing)
    .frame(height: height)
    .background(shape.fill(Color.theme.surfaceInk.opacity(Theme.Opacity.editorFieldFill)))
    .overlay {
      if isFocused {
        shape.strokeBorder(
          Color.theme.accentPrimary.opacity(Theme.Opacity.editorFieldFocus),
          lineWidth: Theme.Layout.editorFieldFocusStroke)
      }
    }
    .contentShape(shape)
    .onTapGesture { focusTarget.focus() }
    .environment(\.editorFieldFocusTarget, focusTarget)
  }
}

@MainActor
final class EditorFieldFocusTarget {
  weak var field: NSTextField?

  func focus() {
    guard let field, field.currentEditor() == nil, let window = field.window else { return }
    window.makeFirstResponder(field)
  }
}

private struct EditorFieldFocusTargetKey: EnvironmentKey {
  static let defaultValue: EditorFieldFocusTarget? = nil
}

extension EnvironmentValues {
  var editorFieldFocusTarget: EditorFieldFocusTarget? {
    get { self[EditorFieldFocusTargetKey.self] }
    set { self[EditorFieldFocusTargetKey.self] = newValue }
  }
}

extension EditorFieldFrame where Accessory == EmptyView {
  init(height: CGFloat, isFocused: Bool, @ViewBuilder content: @escaping () -> Content) {
    self.init(height: height, isFocused: isFocused, content: content, accessory: { EmptyView() })
  }
}

#if DEBUG
  enum EditorFieldFrameFixtures {
    @MainActor static func gallery() -> some View {
      VStack(alignment: .leading, spacing: 12) {
        ForEach([CGFloat(26), 28], id: \.self) { height in
          HStack(spacing: 12) {
            EditorFieldFrame(height: height, isFocused: false) { placeholder("ファイルを絞り込む") }
            EditorFieldFrame(height: height, isFocused: true) { value("Tree") }
            EditorFieldFrame(height: height, isFocused: false) {
              value("isEditorOpen")
            } accessory: {
              count("2/3")
            }
            EditorFieldFrame(height: height, isFocused: true) {
              value("isEditorOpen")
            } accessory: {
              count("2/3")
            }
          }
        }
      }
      .padding(16)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase)
    }

    @MainActor private static func placeholder(_ text: String) -> some View {
      Text(text).font(Font.theme.editorSearchField).foregroundStyle(Color.theme.editorTertiary)
    }

    @MainActor private static func value(_ text: String) -> some View {
      Text(text).font(Font.theme.editorSearchField).foregroundStyle(Color.theme.textPrimary)
    }

    @MainActor private static func count(_ text: String) -> some View {
      Text(text)
        .font(Font.theme.editorBarHint)
        .foregroundStyle(Color.theme.editorMuted)
        .padding(.trailing, Theme.Space.note)
    }
  }

  #Preview("EditorFieldFrame") {
    EditorFieldFrameFixtures.gallery().frame(width: 960, height: 120)
  }
#endif
