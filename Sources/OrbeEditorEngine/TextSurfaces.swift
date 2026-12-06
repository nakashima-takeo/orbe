import AppKit
import OrbeEditorCore

/// Metal で描くテキスト面を作る唯一の入口。本文は渡さない——面は文書と結ばれたときに文書の写しを引く。`omittedLabel` は
/// 打ち切った行の末尾に出す印の文言（打ち切って描かない UTF-16 の単位の数から）。Metal の装置が取れない環境では nil。
@MainActor
public func makeMetalTextSurface(
  style: TextSurfaceStyle, omittedLabel: @escaping @Sendable (Int) -> String
) -> (any TextSurface)? {
  guard RenderThread.device != nil else { return nil }
  return MetalTextSurface(style: style, omittedLabel: omittedLabel)
}

/// Metal で描く面の並びを作る唯一の入口。俯瞰の出し方は `overview`。並びが描くつまみ（色と幅）と見出しの下の影（色）は
/// 見え方 `style` の俯瞰の値を使い、文書の形の上端の余白は `style` の値を使う。Metal の装置が取れない環境では nil。
@MainActor
public func makeMetalSurfaceStack(style: TextSurfaceStyle, overview: StackOverview)
  -> (any SurfaceStack)?
{
  guard RenderThread.device != nil else { return nil }
  return MetalSurfaceStack(style: style, overview: overview)
}

/// いくつかの面への操作を、1 つの取引にまとめる——`body` の中で触れた面（並びの view の枠の変更を含む）は（閉じた面を
/// 除き）、どれも `body` の終わりに 1 回だけ、まとめて確定する（入れ子なら、一番外側の終わり）。表示の構成と並びを置く・
/// 面の枠を置く、を 1 つにまとめれば、面は最後の姿で 1 回だけ折り返す。`body` の中で面から読む
/// 位置と見えている範囲は、確定の前の値——並びから位置を計算して置く仕事は、確定の後に行う `then` に渡す（入れ子なら、
/// 一番外側の確定の後）。
@MainActor
public func transactMetalTextSurfaces(_ body: () -> Void, then: (() -> Void)? = nil) {
  SurfaceTransactions.perform(body, then: then)
}

/// Metal の装置を取り、描画スレッドを起こし、シェーダをコンパイルする——どれも裏で行い、呼び手を待たせない（何度呼んで
/// もよい。装置が無ければ何もしない）。最初の面を出すときにこれらの待ち（合わせて数十 ms）を見せないよう、面が要りそうに
/// なった時点で呼ぶ。済む前に面が要れば、面を作る・描くのは済んでから。
public func prepareMetalTextEngine() {
  DispatchQueue.global(qos: .userInitiated).async {
    guard RenderThread.device != nil else { return }
    _ = RenderThread.shared
  }
}
