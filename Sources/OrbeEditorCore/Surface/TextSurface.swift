import AppKit

/// 文字を描き編集を受ける面の、エンジン非依存の契約。undo・選択・スクロールの正は面にある。契約に面の本文を読む口は
/// 無い——面は編集の通知で置換後の文字列を渡し、Orbe の中で本文を読むのは文書の写し（ロープ）だけ。文書は面の delegate
/// として編集を受け、役割が変わった区間と行の印を知らせる。面は本文を持たず、文書の写し（`surfaceContent`）を引いて
/// 描く（役割→色だけを知る）。
///
/// 面の中で打てる文は、本文と、絵の差し込みの入力欄（`ZoneTextField`）。キーと IME はそのうち 1 つの「主」へ届く。
/// 絵の差し込みの文を選んでいる間は、どちらにも届かない。選択・キャレット・カーソル・続く問い・見えている範囲・強調の
/// 地・字下げと改行の作法・丸ごとの置き換え・undo の区切り、と delegate への知らせは本文だけを指す。入力欄を指す口は
/// 名前で分ける。
///
/// 面は、面の並び（`SurfaceStack`）に載っている間だけ描かれ、位置と見えている範囲を持つ。載せる側は、並びの `view`・
/// `responder` を使う。載っていない面の `viewport` は空で、区間を見せる口と `scroll(to:)` は何もしない。選択・undo・縦の
/// 並び・絵の差し込みは、載っているかに依らない。載っている間は、次のとおり。
/// - 面の中の縦の位置は、並びの位置から、面を載せた区画（`StackSection`）の上端を引いた値。面の範囲には収めない（区画の
///   上端が並びの見えている上端より下に在れば負、面の全体が見えている範囲より上に在れば面の縦の並びの高さを超える）。
/// - 区間を見せる口と `scroll(to:)` は、この位置と、並びの見えている高さ（上端に留まった見出しの下から数える）で行き先を
///   決め、並びを動かす。先頭（上端）に置く位置は、留まった見出しのすぐ下。スクロールできる範囲は並びの範囲。
/// - `viewport` は、並びの見えている範囲と面の交わり（交わりが無ければ見えている高さ 0）。
@MainActor
public protocol TextSurface: AnyObject {
  /// 見えている範囲を本文の言葉で（面の pt は出ない）。
  var viewport: TextViewport { get }

  /// 区間を見せる——縦は方針 `policy` で、横は区間が見えるところまで最小限にスクロールする（区間が 1 行の中なら区間の
  /// 両端、行をまたぐなら先頭。スクロールできる範囲の端で止まる）。判定は面の最新の位置（まだ描いていない位置を含む）で
  /// 行う。選択は動かさない。
  func reveal(_ range: NSRange, policy: TextReveal)

  /// 縦の並びの中の位置 `position` を先頭（上端）に置く（スクロールできる範囲の端で止まる）。横は動かさない。位置は取引の
  /// 確定のときの縦の並びで決まる——同じ取引の中で、この呼び出しの前後に、表示の構成と並びを置き替えても `position` が
  /// 先頭に来る。
  func scroll(to position: RowPosition)

  /// 見えている範囲の先頭（`viewport.top`）を、幅と折り返しに依らない「読んでいた所」で。`viewport` と同じく、取引の中では
  /// 確定の前の値。
  var readingPosition: ReadingPosition { get }

  /// 読んでいた所 `reading` を先頭（上端）に置く（`scroll(to: RowPosition)` と同じく、取引の確定のときの縦の並びで決まる）。
  /// 差し込みの中を指していて、その並びに差し込みが無ければ、行の上端に置く。
  func scroll(to reading: ReadingPosition)

  /// 縦の並びの中の位置 `position` を、行の前の差し込みのうち差し込んだ行だけを数えた座標（と、その項目の中の段）に直す
  /// （絵の差し込みと空きの高さを数えない。絵の差し込みか空きの中なら、その下の差し込んだ行の頭）。絵の差し込みの高さが
  /// 変わっても、同じ差し込んだ行を指す。
  func lineRow(of position: RowPosition) -> LineRow

  /// 差し込んだ行だけを数えた座標 `row` の、今の並びでの位置（`lineRow(of:)` の逆。段は項目の高さで止める）。
  func position(ofLineRow row: LineRow) -> RowPosition

  /// 縦の並びの中の位置 `from` から `to` までを、縦は方針 `policy` で、送り方 `motion` で見せる（範囲は `from` の上端から
  /// `to` の上端まで）。横は `from` の行の行頭が見えるところまで最小限（一瞬）。判定は面の最新の位置（置いたまだ出していない
  /// 位置は、なめらかでも着いた所として数える）で行い、選択は動かさない。
  func reveal(from: RowPosition, to: RowPosition, policy: TextReveal, motion: ScrollMotion)

  /// 並びに置いた絵の差し込み `zone` の中の縦の範囲 `top`〜`bottom`（絵の座標、pt）を、縦は方針 `policy` で、送り方
  /// `motion` で見せる。横は差し込みの下の文書の行の行頭が見えるところまで最小限（一瞬）。差し込みが並びに無ければ何も
  /// しない。判定は `reveal(from:to:policy:motion:)` と同じ位置で行い、選択は動かさない。
  func reveal(
    _ zone: SurfaceZone, from top: CGFloat, to bottom: CGFloat, policy: TextReveal,
    motion: ScrollMotion)

  /// 選択（UTF-16）。置いても見せない——見せるのは `reveal`。置くと本文が主になる（絵の差し込みの文の選択と入力欄から
  /// 本文へ戻る。同じ値でも）。
  var selectedRange: NSRange { get set }

  /// キャレットのオフセット——選択の動く側の端（前へ伸ばした選択なら先頭、それ以外は終わり。選択が空ならその位置）。
  var caretLocation: Int { get }

  /// 全カーソルの選択（主が先頭。カーソルが 1 本なら `selectedRange` だけ）。読むだけで、外から置く選択は `selectedRange`
  /// の 1 本。
  var cursorSelections: [NSRange] { get }

  /// 本文の主の選択（空ならキャレットの語）と同じ文字列をすべて選ぶ（⌘⇧L と同じ命令）。本文が主になる。
  func selectAllOccurrences()

  /// 続いている ⌘D・⌘⇧L の問い（続いていなければ nil）。選択文字列の出現の強調が、⌘D と同じ問いで出すために読む。
  var searchContinuation: SearchQuestion? { get }

  /// 強調の地（種類ごと）。選択の地の上・文字の下に描く。本文と undo に載らない描画で、次に置き直すか空を置くまで
  /// 残る。`ranges` は昇順・重ならないこと（面は二分探索で可視ぶんだけ描く）。現在の一致の行は行全体にも地が付く。
  func setHighlights(_ ranges: [NSRange], for kind: TextHighlightKind)

  /// 字下げの作法（単位とタブか）。文書が本文から検出して押し、面は単位をタブの表示幅と装備の段に写す。編集する面は、
  /// Tab で入れる字（空白かタブか）と字下げの幅にも使う。
  func setIndentation(_ indentation: Indentation)

  /// 改行の作法。文書が本文から検出して押す。編集する面は、Enter で入れる改行と、貼る・落とす文字列の改行に使う。
  func setLineBreak(_ lineBreak: LineBreak)

  /// undo の履歴にここで区切りを置く。打鍵のまとまりは区切りをまたがない
  /// （保存が呼ぶ——⌘Z が保存前の打鍵まで一緒に戻さないため）。
  func markUndoBoundary()

  /// 変換中の IME の文字を確定する（変換中でなければ何もしない。変換は面に 1 つで、主の場——本文か入力欄——のもの）。
  /// 未確定の文字は既に文にあるので、文は変わらない——変換の状態と IME の状態を揃える。載せる側が、面の外へ焦点や
  /// 読み取りが移るコマンドを走らせる前に呼ぶ。
  func commitMarkedText()

  /// 本文を丸ごと置き換える編集。通常の編集と同じく undo に載り（読むだけの面では載せず、それまでの取り消しも捨てる）、
  /// `didChange` を呼び出しから戻るまでに同期で 1 回通す（外部で書き換えられたファイルの差し替えが呼ぶ——文書の写し・
  /// 構文・ハンクが打鍵と同じ経路で追従する）。変換中の IME セッションは置き換える前に畳む（その取り消しの `didChange`
  /// が 1 回先に通る）。置き換え後の選択は解け、キャレットは同じオフセット（本文が短ければ末尾）。
  func replaceAll(with text: String)

  /// 役割が変わった（裏から届いた役割で）。面は区間に掛かる行を描き直す。
  func rolesDidChange(_ ranges: IndexSet)

  /// 行の印（git ガター）。文書がハンクから作り、押す時点の文書の写しの行で書いて押す。面は描くだけで規則を持たない。
  func setLineMarks(_ marks: LineMarks)

  /// 表示の構成と縦の並び——差し込むもの（差し込んだ行・絵の差し込み）と、文書の行の区間の見え方——を、1 つの操作で丸ごと
  /// 置く（片方だけが新しい姿は確定しない）。同じ値の押し直しは何もしない。境と区間の始まりは置く時点の文書の写しの行で
  /// 書き、その行の範囲（境は `0...行数`、区間の始まりは `0..<行数` で昇順・重ねない）に収め（編集の知らせの中なら編集後の
  /// 写し。面はその編集の境のずらしを知らせの前に済ませている）、差し込みはミニマップを出さない構成にだけ置く。同じ絵の
  /// 差し込みは並びに 1 度だけ置き、入力欄の id は面の中で重ねない。差し込んだ行が指す行は出どころ
  /// （`SurfaceRows.sources`）の写しの行の範囲に収める——どれを破っても呼び手の誤り。行の型の番号が表示の構成の
  /// `lineStyles` の外を指せば型なし。出どころの写しは置いたときに引く。
  ///
  /// 置いた後は、面自身の編集で境が上の行に付いて動く（境 `line` は行 `line`−1 の中身の終わりに付き、そこから始まる
  /// 編集では動かず、付き先を消した編集では消した区間の始まりの行の後へ寄り、付き先より前の編集の行の増減だけずれる。
  /// 境 0 は動かない。区間の始まりも同じ規則で動き、もう一方の番号は変わらない）。差し込みの高さが変わっても、
  /// 見えている先頭の行は画面の同じ位置に残る（面の並びが別の区画を基準に位置を保つ間を除く
  /// → `SurfaceStack.anchorSection`）。面は置いた絵の差し込みを保持し、置き直しで外れたものは手放す。
  /// 面の中の本文の区画の幅で、絵の差し込みに絵を問う——番号の列・記号の列・印の列で本文の区画の幅が変われば、新しい幅で
  /// 問い直す。
  ///
  /// 字の範囲（`SurfaceRows.characters`）は、行の番号を文書か出どころの写しの行の範囲に、見え方の番号を表示の構成の
  /// `characterStyles` の範囲に収める。面自身の編集では、範囲は残った字に付いて動く。置き換えた区間に掛かる・接する
  /// 範囲は、置き換えた後の区間まで広がる（→ `RowRanges.track`）。
  ///
  /// 行の中へ差し込む字（`SurfaceRows.insertedCharacters`）も、行・出どころ・見え方の番号を同じ範囲に収め、面自身の編集では、
  /// 付き先が字の範囲と同じ規則で動く。付き先と字を取る範囲のうち、行の中身の長さを超える分は切り詰める。ミニマップを出さない
  /// 構成にだけ置く。
  ///
  /// 面は、本文と、差し込んだ行が指す出どころの行の UTF-8 のバイト数の合計（相手どうしの 2 面では、2 面の和）が、
  /// 面を作ったときの見え方の上限（`TextSurfaceStyle.wrapLimit`）以下の間だけ、文書の行と差し込んだ行を本文の区画の
  /// 幅で段に折り返す（上限を超えた面は、どちらも折り返さず、横にスクロールする）。折り返すかに、表示の構成は関わらない。
  /// 折り返しが変わっても、見えていた先頭の段の頭の字は画面の同じ位置に残る（面の並びが別の区画を基準に位置を保つ間を除く）。
  func setPresentation(_ presentation: SurfacePresentation, rows: SurfaceRows)

  /// 置いてある並びの字の範囲（`SurfaceRows.characters`）だけを置き直す。並び・折り返し・高さ・スクロールの位置は変わらない。
  /// 同じ値の押し直しは何もしない。
  func setCharacters(_ characters: SurfaceCharacters)

  /// 置いてある並びの、行の中へ差し込む字（`SurfaceRows.insertedCharacters`）だけを置き直す。前と違う行だけを折り返し直し、
  /// 見えている先頭の行を画面の同じ位置に保つ。同じ値の押し直しは何もしない。
  func setInsertedCharacters(_ characters: InsertedCharacters)

  /// 並びの出どころの役割が変わった（裏から届いた役割で。区間は出どころの写しの座標）。面は出どころの写しを引き直し、区間の
  /// 行を指す差し込んだ行を描き直す。
  func rowSourceRolesDidChange(_ ranges: IndexSet)

  /// 載せる側の中身や状態（ホバー・文の長さ）が変わった——面が今の幅で絵を問い直す（高さが変われば並びを組み直す）。
  /// 取引の中（面の入力の処理の中・入力欄の知らせの中）で呼べば、その取引と同じコマに出る。
  /// 置いていない絵の差し込みなら何もしない。
  func redrawZone(_ zone: SurfaceZone)

  /// 入力欄の文を置き換える（送った後に空にするなど）。入力欄の場の丸ごとの置き換えで、前後に undo の区切りを置く。
  func replaceText(of field: ZoneTextField, with text: String)

  /// 入力欄を主（キーと IME の行き先）にする。面の並びに載った面なら、入力欄を押したときと同じく、並びのキーの行き先も
  /// この面へ移す。確定するときに、載せる側が描いたどの絵にもその入力欄が無ければ本文が主になる。
  func focus(_ field: ZoneTextField)

  /// 本文を編集できるか（既定は true）。false の面では、打鍵・削除・IME の変換・カット・ペースト・落とす・
  /// undo / redo・サービスの書き込みが本文を変えず、編集のメニューの項目も無効になる——
  /// 選択・コピー・検索・スクロールは効く。載せる側の `replaceAll` は通るが、undo に載らず、それまでの取り消しも
  /// 捨てる。絵の差し込みの入力欄は、本文が読むだけでも打てる。
  var isEditable: Bool { get set }

  /// 面を閉じる——手放す前に呼ぶ（呼ばずに手放しても、同じに閉じる）。閉じた面は、この後の操作を確定しない（今の姿の
  /// まま。使わない）。面の並びの左右の面の区画で相手を持っていれば相手の関係が外れ、残った面は、相手と同じ高さの空きの
  /// 高さが 0 になり、項目の高さは段の数に戻り、折り返すかは自分の字の量だけで決まる。
  func close()

  /// 面を載せる側（弱い参照）。面が本文の外のこと（ファイルを開く・パスの文字列・右クリックのメニュー・URL）を問う口。
  var host: TextSurfaceHost? { get set }

  var delegate: TextSurfaceDelegate? { get set }
}

/// 面を載せる側——開くこと・根・言語は載せる側の関心で、面は知らない。面はそれらをこの口で問う。
@MainActor
public protocol TextSurfaceHost: AnyObject {
  /// ファイルを開く（Finder から本文へ落とされた）。
  func openFiles(_ urls: [URL])
  /// ファイルのパスを本文に入れる文字列（⇧ を押して落とされた・Finder でコピーしたファイルを貼った）。
  func insertionText(forFiles urls: [URL]) -> String
  /// 押した所 `target` の右クリックのメニュー。項目を決めるのは載せる側だけ。`surface` は押した面で、行の意味はこの面で
  /// 決まる（面の並びが描く絵の文なら nil）。
  func contextMenu(for target: SurfaceMenuTarget, on surface: (any TextSurface)?) -> NSMenu
  /// 本文の URL が ⌘クリックされた。元記述文字列（パーセント符号化前）を渡す。
  func openLink(_ raw: String)
  /// ホバー中のリンク（本文の ⌘ ホバー・絵の差し込みの通常ホバー）が変化した。`url` が `nil` で消去、`windowPoint` は窓座標。
  func hoveredLinkDidChange(_ url: String?, at windowPoint: NSPoint?)
  /// 面で Esc が押された（変換中でない）。載せる側が使えば true——面は使われなかった Esc だけを自分で使う（カーソルを
  /// 1 本に戻す・選択を解く）。順序は VS Code と同じく、載せる側の部品（検索バー）が先。
  func consumeEscape() -> Bool
}

@MainActor
public protocol TextSurfaceDelegate: AnyObject {
  /// 本文が変わった（置換後の文字列つき）。面の本文のすべての変更がここを通る。1 回の操作の編集を束で渡す——束は重ならない
  /// 昇順の列で、どの範囲も束の前の本文の座標で書く（VS Code の編集の適用と同じ）。
  func surface(_ surface: any TextSurface, didChange edits: [TextEdit])
  /// 面に焦点が来た・外れた——面を載せた並びの view が first responder で、面がその並びのキーの行き先か（入力欄で打つ間も
  /// 同じ）。
  func surface(_ surface: any TextSurface, focusDidChange focused: Bool)
  /// `viewport` が変わった（スクロール・窓の高さ）。
  func surfaceDidChangeViewport(_ surface: any TextSurface)
  /// 並びが受けた利用者の操作（数えるもの → `SurfaceStackDelegate.stackDidReceiveUserInput`）のうち、この面へ回したもの。点を
  /// 持つ操作（押下・右クリック・ドロップ）は点の下の面へ、ほかはキーの行き先の面へ回す。
  func surfaceDidReceiveUserInput(_ surface: any TextSurface)
  /// 選択が変わった——どれかのカーソルの選択か、続いている ⌘D の問いが変わった。
  func surfaceDidChangeSelection(_ surface: any TextSurface)
  /// 文書の写し（本文・役割の並び・版）。面が、結ばれたとき・`rolesDidChange` と `setLineMarks` を受けたとき・自分が
  /// 出した編集の通知から戻ったときに引いて描く。文書はどの知らせも自分の写しを更新した後に出すので、
  /// 引いた写しは知らせと同じ版。
  func surfaceContent(_ surface: any TextSurface) -> SurfaceContent
}

extension TextSurface {
  /// 一瞬で見せる（→ `reveal(from:to:policy:motion:)`）。
  public func reveal(from: RowPosition, to: RowPosition, policy: TextReveal) {
    reveal(from: from, to: to, policy: policy, motion: .instant)
  }

  /// 一瞬で見せる（→ `reveal(_:from:to:policy:motion:)`）。
  public func reveal(_ zone: SurfaceZone, from top: CGFloat, to bottom: CGFloat, policy: TextReveal)
  {
    reveal(zone, from: top, to: bottom, policy: policy, motion: .instant)
  }
}

extension TextSurfaceHost {
  public func hoveredLinkDidChange(_ url: String?, at windowPoint: NSPoint?) {}
}

extension TextSurfaceDelegate {
  public func surfaceDidReceiveUserInput(_ surface: any TextSurface) {}
}

/// 文書の写し——本文のロープ・役割の並び・版の組。値として写すのは O(1) で、変わらないので、描画のスレッドがロックも
/// 複写も無しで読める。
public struct SurfaceContent: Sendable {
  public let text: TextRope
  public let roles: RoleRuns
  public let version: Int

  public init(text: TextRope, roles: RoleRuns, version: Int) {
    self.text = text
    self.roles = roles
    self.version = version
  }
}

/// 強調の地の種類。重ね順は下から 選択文字列の出現 → 語の出現 → 検索の一致 → 現在の一致（現在の一致の行全体の地は
/// それらより下）。
public enum TextHighlightKind: Sendable {
  case selectionOccurrence
  case wordOccurrence
  case findMatch
  case currentFindMatch
}

/// 見えている範囲を本文の言葉で表したもの。`top` は先頭に見えている所（縦の並びの中の位置。文書の行の中ならその行の中の段
/// ——折り返さない行は段 0、差し込みの中なら、その下の文書の行と差し込みの中の段——段の粒度で、差し込みの中でも 1 段越えれば
/// 変わる）、`visibleLines` は見えている高さに入る段の数（小数）、`lines` は見えている文書の行の区間の配列（上から。畳んだ行
/// （→ `SurfaceRows.folds`）を除いた、続いて見えている行の範囲ごと。畳みが無ければ範囲は 1 つ）。文書の構文が見えている行を
/// 先に解き、diff が位置を引き継ぐのに使う。
public struct TextViewport: Equatable, Sendable {
  public var top: RowPosition
  public var visibleLines: CGFloat
  public var lines: [ClosedRange<Int>]

  public init(top: RowPosition, visibleLines: CGFloat, lines: [ClosedRange<Int>]) {
    self.top = top
    self.visibleLines = visibleLines
    self.lines = lines
  }

  public static let empty = TextViewport(top: RowPosition(line: 0), visibleLines: 0, lines: [])
}
