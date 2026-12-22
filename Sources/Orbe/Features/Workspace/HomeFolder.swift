import Foundation
import OrbePaths

/// Home の root（ホームディレクトリ直下のチャネルごとのフォルダ。隔離起動では隔離先の `home/`）と、その用意。
enum HomeFolder {
  /// テスト用にフォルダを差し替える（他の永続ファイルと同じく隔離ハーネスが設定する）。
  nonisolated(unsafe) static var urlOverride: URL?

  /// フォルダの場所。フォルダの有無は問わない。
  static var url: URL {
    urlOverride
      ?? url(
        isolatedStateDir: StateDir.isolatedBase,
        home: FileManager.default.homeDirectoryForCurrentUser, channel: OrbePaths.channel)
  }

  /// 場所の規則。隔離起動なら隔離先の `home/`、そうでなければ `home` の下のチャネルごとの名前
  /// （release は `orbe`、dev は `orbe-dev`）。隔離したインスタンスに本物のフォルダを触らせない。
  static func url(isolatedStateDir: URL?, home: URL, channel: OrbePaths.Channel) -> URL {
    if let isolatedStateDir {
      return isolatedStateDir.appendingPathComponent("home", isDirectory: true)
    }
    let name =
      switch channel {
      case .release: "orbe"
      case .dev: "orbe-dev"
      }
    return home.appendingPathComponent(name, isDirectory: true)
  }

  /// フォルダが無ければ作る。在れば中身に触らない。失敗はログに残し、次の起動で再挑戦する。
  static func ensureDirectory() {
    do {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    } catch {
      NSLog("%@", "[home] folder not created: \(error)")
    }
  }
}
