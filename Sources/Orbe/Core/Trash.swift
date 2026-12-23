import Foundation

/// ファイルとフォルダを利用者のゴミ箱へ移す窓口。
/// テスト隔離では `TestIsolation.beginCase()` が、行き先をテストごとのフォルダへ差し替える。
enum Trash {
  /// 行き先の差し替え。nil なら利用者のゴミ箱。
  nonisolated(unsafe) static var directoryOverride: URL?

  /// `url` をゴミ箱へ移す（symlink はリンクだけ）。失敗したら元のまま残る。外付けやネットワークのディスクでは時間がかかりうるので、
  /// 裏のスレッドで呼ぶ。
  static func move(_ url: URL) throws {
    try move(url, into: directoryOverride)
  }

  /// `url` を裏のスレッドでゴミ箱へ移し、できたかを main で知らせる。行き先は、頼んだ時点の差し替えで決まる。
  static func move(_ url: URL, completion: @escaping (Bool) -> Void) {
    let directory = directoryOverride
    DispatchQueue.global(qos: .userInitiated).async {
      let moved = (try? move(url, into: directory)) != nil
      DispatchQueue.main.async { completion(moved) }
    }
  }

  private static func move(_ url: URL, into directory: URL?) throws {
    guard let directory else {
      try FileManager.default.trashItem(at: url, resultingItemURL: nil)
      return
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try FileManager.default.moveItem(
      at: url, to: directory.appendingPathComponent(url.lastPathComponent))
  }
}
