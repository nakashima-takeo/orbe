import Foundation

/// 文書の見せ方。
enum DocumentForm {
  /// コード表示——書かれた字のまま、テキスト面に出す。
  case code
  /// 整形表示——`RenderedFormat` の文書を、整えた姿で出す。
  case rendered
}

/// 整形できる文書の種類（拡張子で決まる）。
enum RenderedFormat {
  case markdown
  case svg

  init?(_ url: URL) {
    switch url.pathExtension.lowercased() {
    case "md", "markdown": self = .markdown
    case "svg": self = .svg
    default: return nil
    }
  }
}
