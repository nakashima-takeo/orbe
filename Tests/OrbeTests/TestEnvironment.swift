import Darwin.crt_externs
import Foundation

/// テストのプロセスの環境変数を変える唯一の窓口。
///
/// 今の環境変数の配列（`environ`）には触らず、変更を加えたコピーを作って、`environ` をそこへ向ける。libghostty は
/// `ghostty_init` の時点の配列を、コピーを取らずに読み続けるので、`setenv`・`unsetenv` で配列を書き換えると、その後の
/// libghostty の処理がクラッシュしうる。
enum TestEnvironment {
  /// テスト 1 件が最初に変える直前の配列。変えていなければ nil。
  private nonisolated(unsafe) static var original:
    UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?

  /// 全テストに共通のベースラインを変える（`nil` で外す）。`TestIsolation.installOnce` が呼ぶ。
  static func setBaseline(_ changes: [String: String?]) {
    replaceEnviron(applying: changes)
  }

  /// テスト 1 件の間だけ変える（`nil` で外す）。戻すのは隔離ハーネス。
  ///
  /// libghostty が自分で読む環境変数（`XDG_CONFIG_HOME`・`SHELL` など）と、タブのシェルの土台になる環境は、これでは
  /// 変えられない。`ghostty_init` の後に変えても libghostty には届かず、前に変えると `restore` の後も libghostty には
  /// 残る。これらは `TestIsolation.installOnce` で決める。
  static func set(_ changes: [String: String?]) {
    if original == nil { original = _NSGetEnviron().pointee }
    replaceEnviron(applying: changes)
  }

  /// `set` の前の配列へ戻す。`TestIsolation.endCase` が呼ぶ。
  static func restore() {
    guard let original else { return }
    _NSGetEnviron().pointee = original
    self.original = nil
  }

  /// 文字列も複製するのは、libc が値の書き換えで元の文字列を上書き・解放するため。前の配列は、libghostty や
  /// バックグラウンドのスレッドが読んでいるかもしれないので解放しない。
  private static func replaceEnviron(applying changes: [String: String?]) {
    var entries: [UnsafeMutablePointer<CChar>?] = []
    var cursor = _NSGetEnviron().pointee
    while let entry = cursor?.pointee {
      let isChanged = changes.keys.contains { strncmp(entry, "\($0)=", $0.utf8.count + 1) == 0 }
      if !isChanged { entries.append(strdup(entry)) }
      cursor = cursor?.advanced(by: 1)
    }
    for (name, value) in changes {
      if let value { entries.append(strdup("\(name)=\(value)")) }
    }
    entries.append(nil)
    let copy = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: entries.count)
    copy.initialize(from: entries, count: entries.count)
    _NSGetEnviron().pointee = copy
  }
}
