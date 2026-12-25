/// 開いた文書の中の、見せる所。どの見せ方で見せるかは、開く側が決める（→ `EditorPaneView.revealOpened`）。
enum DocumentTarget {
  /// 人が指した行。
  case pointed(UntrustedLink.LineTarget)
  /// 人が行を指さずに開いたときに、Orbe が補った行。
  case suggested(UntrustedLink.LineTarget)
  /// Markdown の文書の見出し（書かれたままの、`#` より後ろ）。
  case heading(String)
}
