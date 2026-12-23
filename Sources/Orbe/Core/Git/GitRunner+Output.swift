import Foundation

extension GitRunner {
  /// git の出力を読む。不正なバイトだけを U+FFFD に置き換える——厳密に読むと、同じ出力の読める部分まで失う。UTF-8 でない
  /// 著者名や題（古い git・他の VCS から取り込んだ履歴）は、encoding ヘッダが無ければ `git log --encoding=UTF-8` でも
  /// 変換されずに出る。
  static func lossyUTF8(_ bytes: Data) -> String {
    // swiftlint:disable:next optional_data_string_conversion
    String(decoding: bytes, as: UTF8.self)
  }

  struct Output {
    let status: Int32
    let stdout: Data
    let stderr: Data
    /// 終わり方。`status` の値で見分けさせない（`-1` は起動失敗にも打ち切りにも使う）。
    let ending: Ending
    /// git の終了を観測できたか。打ち切った後に「作りかけの成果物が残っているか」で成否を
    /// 読み替える呼び出し側は、その判定が意味を持つ前提としてこれを見る。
    let exited: Bool

    var timedOut: Bool { ending == .timedOut }
    var stdoutText: String { GitRunner.lossyUTF8(stdout) }
    var stderrText: String { GitRunner.lossyUTF8(stderr) }
    var isSuccess: Bool { status == 0 }
  }

  /// 実行の終わり方。
  enum Ending: Equatable {
    /// git が自分で終わった（成否は `status`）。
    case completed
    /// 無出力が続いて打ち切った。
    case timedOut
    /// 止めた（`Handle.cancel`）。起こす前に止めたなら git は起きていない。
    case cancelled
    /// 起動できなかった（`stderr` にその理由）。
    case launchFailed
  }
}
