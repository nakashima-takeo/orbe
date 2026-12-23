import Foundation

/// ファイルとフォルダを利用者のゴミ箱へ移す窓口。
/// テスト隔離では `TestIsolation.beginCase()` が、行き先をテストごとのフォルダへ差し替える。
enum Trash {
  /// 行き先の差し替え。nil なら利用者のゴミ箱。
  nonisolated(unsafe) static var directoryOverride: URL?

  /// `url` をゴミ箱へ移す（symlink はリンクだけ）。失敗したら元のまま残る。外付けやネットワークのディスクでは時間がかかりうるので、
  /// 裏のスレッドで呼ぶ。
  static func move(_ url: URL) throws {
    guard let directory = directoryOverride else {
      try FileManager.default.trashItem(at: url, resultingItemURL: nil)
      return
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try FileManager.default.moveItem(
      at: url, to: directory.appendingPathComponent(url.lastPathComponent))
  }
}
