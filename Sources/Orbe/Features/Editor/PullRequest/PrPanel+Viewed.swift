import Foundation

/// PR のパネルの変更ファイルの確認済み——1 つのファイルか、フォルダの配下をまとめて切り替え、配下の確認済みを数える。
extension PrPanel {
  /// ファイル `path` の確認済みを切り替える。
  func toggleViewed(_ path: String) {
    guard let state else { return }
    state.setViewed(!state.isViewed(path), paths: [path])
  }

  /// フォルダの配下 `files` をまとめて切り替える——全部が確認済みなら全部外し、そうでなければ全部付ける。
  func toggleViewed(folder files: [String]) {
    guard let state else { return }
    let all = files.allSatisfy(state.isViewed)
    state.setViewed(!all, paths: files)
  }

  /// 配下 `files` の確認済みの数。
  func viewedCount(of files: [String]) -> Int {
    guard let state else { return 0 }
    return files.count(where: state.isViewed)
  }
}
