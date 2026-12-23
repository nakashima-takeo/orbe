import AppKit
import GhosttyKit

/// Finder からのファイル/フォルダ D&D を受理し、フルパスをカーソル位置へテキスト挿入する。
extension SurfaceView {
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    sender.draggingPasteboard.canReadObject(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard
      let urls = sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      !urls.isEmpty
    else { return false }

    // ドロップ先 surface へフォーカスを移す。移さないと、挿入されたパスが見えている surface と
    // 後でユーザーが押す Enter の実行先が食い違う（mouseDown と同じ理由）。
    window?.makeFirstResponder(self)

    let text = urls.map { Self.escapeShellPath($0.path) }.joined(separator: " ")
    insertText(text, replacementRange: NSRange(location: 0, length: 0))
    return true
  }

  /// シェルに渡せるようパスをバックスラッシュエスケープする（端末の入力の行へ入れる用途。コマンド文字列をまるごと
  /// クォートする用途ではない）。文字集合は upstream Ghostty 本家 `Ghostty.Shell.escape`
  /// （ghostty の macos/Sources/Ghostty/Ghostty.Shell.swift）に合わせる。
  ///
  /// 上流と違う点は 2 つで、上流追随の際にも保つ。
  /// - 書記素クラスタでなくスカラーで調べる。シェルはバイトで読むので、`;` の後に結合文字が続く名前も、`;` を
  ///   エスケープしなければそこでコマンドが区切られる。
  /// - 制御文字（一般カテゴリ Cc）を取り除く。`\` を前置しても、続く生バイトは行編集のキー操作として解釈される——改行を
  ///   含む名前のファイル（APFS 上で作れる）では Enter を押していないのに行が実行され、タブ文字では補完が起動する。書式文字（Cf）は
  ///   絵文字をつなぐ文字などで、除くと実在するファイルを指せなくなるので残す。
  static func escapeShellPath(_ path: String) -> String {
    let escapeScalars: Set<Unicode.Scalar> = [
      "\\", " ", "(", ")", "[", "]", "{", "}", "<", ">", "\"", "'", "`", "!", "#", "$", "&", ";",
      "|", "*", "?",
    ]
    var result = String.UnicodeScalarView()
    for scalar in path.unicodeScalars where scalar.properties.generalCategory != .control {
      if escapeScalars.contains(scalar) { result.append("\\") }
      result.append(scalar)
    }
    return String(result)
  }
}
