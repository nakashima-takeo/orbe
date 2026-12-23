import OrbeTestSupport
import XCTest

@testable import Orbe

/// 端末の入力の行へ入れるパス（Finder からのドロップと、エディターからの参照）のエスケープ。壊れると、名前の一部がコマンド
/// として実行されるか、パスが途中で切れて別のファイルを指す。
/// 実 Finder ドラッグの受理（draggingEntered/performDragOperation）は実機確認が要るため対象外。
final class DragDropPathEscapeTests: OrbeTestCase {
  /// どんな記号を含む名前も、↵ を押した後にシェルは元のままの 1 つの引数として読む。結合文字が続く記号も同じで、絵文字を
  /// つなぐ書式文字は残る。
  func testTheShellReadsAnyPathAsOneUnchangedArgument() throws {
    let names = [
      "My Documents", "a(b)[c]{d,e}", "a&b;c|d", "a'b\"c`echo d`", "a$HOME$(echo b)", "#a!b",
      "a<b>c*d?e", "a\\b", "a;\u{301}echo b", "a \u{301}b", "👨‍👩‍👧",
    ]
    let line = names.map(SurfaceView.escapeShellPath).joined(separator: " ")
    for shell in InteractiveShell.allCases {
      XCTAssertEqual(try shell.arguments(typed: line, home: TestScratch.caseDir), names, "\(shell)")
    }
  }

  /// 制御文字は取り除く。端末へ届くと行編集のキー操作になる。`\` を前置しても、改行は ↵ を押していないのに行を実行し、タブは
  /// 補完を起こす。
  func testControlCharactersAreRemoved() {
    XCTAssertEqual(
      SurfaceView.escapeShellPath("/tmp/a\nb\rc\r\nd\te\u{01}f\u{1B}g\u{7F}h"), "/tmp/abcdefgh")
  }
}
