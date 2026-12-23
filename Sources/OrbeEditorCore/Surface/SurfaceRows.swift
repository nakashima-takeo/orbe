import Foundation

/// 面の縦の並びに、文書の行と行の間へ差し込むもの（→ `TextSurface.setPresentation(_:rows:)`）と、文書の行の見え方。
/// 差し込みは行に数えない描画で、本文にも undo にも載らない——行番号・選択・編集は、文書の行だけを見る（見えている範囲は
/// 縦の並びの中の位置で表す。→ `TextViewport`）。
public struct SurfaceRows {
  /// 境の昇順の差し込みの列。同じ境の差し込みは、列の順に上から並ぶ。
  public var insertions: [RowInsertion]
  /// 文書の行の区間の見え方（始まりの行の昇順）。最初の区間より上の行は、型も「もう一方の番号」も持たない。
  public var spans: [LineSpan]
  /// 差し込んだ行が指す行の出どころの配列（行を指す差し込んだ行が無ければ空でよい）。
  public var sources: [any SurfaceRowSource]
  /// 見え方を替える字の範囲（文書の行の範囲は、置く時点の文書の写しの行で書く。行は昇順、行の中の範囲は昇順で交わらない）。
  /// 面自身の編集で字に付いて動く（→ `TextSurface.setPresentation`）。範囲だけを置き直すなら `TextSurface.setCharacters`。
  public var characters: SurfaceCharacters
  /// 行の中へ差し込む字（文書の行への差し込みは、置く時点の文書の写しの行で書く。行は昇順、行の中の付き先は昇順で交わらず、
  /// 始まりが重ならない。字を取る範囲も昇順で交わらない）。差し込んだ字は、選べず、選択・コピー・検索・保存に入らず、幅に数えて
  /// 折り返す。面自身の編集で付き先に付いて動く（→ `TextSurface.setPresentation`）。差し込みだけを置き直すなら
  /// `TextSurface.setInsertedCharacters`。
  public var insertedCharacters: InsertedCharacters
  /// 行の頭の印の知らせを受けるもの（面は弱く持つ。最後に置いた並びの受け手だけが受ける——中身が今と同じ並びを置けば、
  /// 面は並びを置き直さず、受け手だけを付け替える）。
  public var leadingMarkTarget: (any SurfaceLeadingMarkTarget)?
  /// 畳む文書の行の範囲の配列（昇順で重ならず、どれも空でない。置く時点の文書の写しの行で書く）。畳んだ行は描かず、当たらず、
  /// 行番号も選択の地も出さない。表示の構成が帯（`SurfacePresentation.foldBand`）を持てば、空でない畳みは帯の高さを占め、
  /// 畳みの最初の行の位置に帯が出る。持たなければ、畳んだ行は高さ 0。文書・undo・選択の値は変わらない（畳みをまたぐ選択は
  /// 畳んだ字を含む）。畳むのは文書の行だけで、境の差し込みは畳まない。面は畳みの始まりと終わりを、差し込みの境と同じ
  /// 規則で面自身の編集に追従させ、置いた配列の数と順を保つ（編集で空になった畳みも残し、その畳みは帯を持たない）——面が
  /// 畳みを指すときは、置いた配列の添字で指す。相手どうしの 2 面の畳みは、同じ数・同じ順で対応させる（帯の高さと
  /// ホバーを左右で揃えるため。面は確かめない）。キーでの移動とクリック・ドラッグは、見えている行にだけ着く。
  public var folds: [Range<Int>]
  /// 畳みの知らせを受けるもの（面は弱く持つ。最後に置いた並びの受け手だけが受ける——中身が今と同じ並びを置けば、面は
  /// 並びを置き直さず、受け手だけを付け替える）。
  public var foldTarget: (any SurfaceFoldTarget)?
  /// 操作ガターのボタン押下の知らせを受けるもの（面は弱く持つ）。
  public var actionGutterTarget: (any SurfaceActionGutterTarget)?
  /// 変更行の行番号選択の知らせを受けるもの（面は弱く持つ）。
  public var numberSelectTarget: (any SurfaceNumberSelectTarget)?

  public init(
    insertions: [RowInsertion] = [], spans: [LineSpan] = [],
    sources: [any SurfaceRowSource] = [], characters: SurfaceCharacters = SurfaceCharacters(),
    insertedCharacters: InsertedCharacters = InsertedCharacters(),
    leadingMarkTarget: (any SurfaceLeadingMarkTarget)? = nil, folds: [Range<Int>] = [],
    foldTarget: (any SurfaceFoldTarget)? = nil,
    actionGutterTarget: (any SurfaceActionGutterTarget)? = nil,
    numberSelectTarget: (any SurfaceNumberSelectTarget)? = nil
  ) {
    self.insertions = insertions
    self.spans = spans
    self.sources = sources
    self.characters = characters
    self.insertedCharacters = insertedCharacters
    self.leadingMarkTarget = leadingMarkTarget
    self.folds = folds
    self.foldTarget = foldTarget
    self.actionGutterTarget = actionGutterTarget
    self.numberSelectTarget = numberSelectTarget
  }
}

/// 畳み（→ `SurfaceRows.folds`）の知らせを受けるもの。
@MainActor
public protocol SurfaceFoldTarget: AnyObject {
  /// 選択が変わった取引で、空の選択（キャレット）が畳んだ行に在る——`folds` はキャレットの在る畳みの、置いた配列の添字。
  /// 面は取引の確定の最初（絵の差し込みを今に合わせる前）に呼ぶ。受け手がその場で並びを置き直せば、置き直しは同じ確定に
  /// 入る（キャレットを見せるスクロールの位置は、置き直した並びで決まる）。範囲の選択と、並びを置いただけの取引では呼ばない。
  func surface(_ surface: any TextSurface, didEnterFolds folds: IndexSet)

  /// 畳み `fold`（置いた配列の添字）の帯を押して、同じ帯の上で離した。面は取引の中で呼ぶ（受け手が置き直した並びは同じ
  /// 取引に入る）。キャレットは動かさない。
  func surface(_ surface: any TextSurface, didPressFold fold: Int)
}

/// 行の頭の印（→ `SurfacePresentation.leadingMark`）の知らせを受けるもの。
@MainActor
public protocol SurfaceLeadingMarkTarget: AnyObject {
  /// 印を押して離した——並びの順で最初の行 `first` から最後の行 `last` まで（押して離しただけなら、2 つは同じ行。引いた
  /// なら、押した行と、最後にポインタの下に在った同じ組の行）。離した所が印の外でも知らせる。引いている間に並びを置き
  /// 直されたら、知らせない。
  func surface(
    _ surface: any TextSurface, didMarkFrom first: LeadingMarkLine, to last: LeadingMarkLine)
}

/// 印の行——文書の行か、差し込んだ行が指す出どころの行（どちらも 0 始まり）。
public enum LeadingMarkLine: Equatable, Sendable {
  case document(Int)
  case source(Int)
}

/// 差し込んだ行の出どころ——差し込んだ行が指す行の本文と役割の写しを持つもの（diff の古い側の版）。面は並びを置いたときと、
/// 出どころの役割が変わったと知らされたとき（`TextSurface.rowSourceRolesDidChange`）に写しを引いて描く。写しの本文は、
/// 出どころが同じ（同じ参照の）間は変わらない（変わるなら、別の出どころで並びを置き直す）——面は、同じ出どころの行の
/// 折り返しを覚えて使い回す。
@MainActor
public protocol SurfaceRowSource: AnyObject {
  var rowSourceContent: SurfaceContent { get }
}

/// 操作ガターのボタン 1 つ。
public struct GutterButton: Equatable, Sendable {
  public var id: Int
  public var style: Int

  public init(id: Int, style: Int) {
    self.id = id
    self.style = style
  }

  @inlinable
  public static func == (lhs: GutterButton, rhs: GutterButton) -> Bool {
    lhs.id == rhs.id && lhs.style == rhs.style
  }
}

/// 操作ガターの左右 2 スロットのボタン組。
public struct GutterButtons: Equatable, Sendable {
  /// 左スロット。
  public var leading: GutterButton?
  /// 右スロット。
  public var trailing: GutterButton?

  public init(leading: GutterButton? = nil, trailing: GutterButton? = nil) {
    self.leading = leading
    self.trailing = trailing
  }

  @inlinable
  public static func == (lhs: GutterButtons, rhs: GutterButtons) -> Bool {
    lhs.leading == rhs.leading && lhs.trailing == rhs.trailing
  }
}

/// 操作ガターのボタン押下の知らせを受けるもの。
@MainActor
public protocol SurfaceActionGutterTarget: AnyObject {
  func surface(_ surface: any TextSurface, didPressGutterButton id: Int)
}

/// 行番号選択の対象行（文書の行か、差し込んだ行の出どころと行。どちらも 0 始まり）。
public enum NumberSelectRow: Equatable, Hashable, Sendable {
  case document(Int)
  case inserted(source: Int, line: Int)
}

/// 行番号選択の操作。
public enum NumberSelectEvent: Equatable, Sendable {
  case toggle(NumberSelectRow, group: Int)
  case extend(to: NumberSelectRow, group: Int)
  case drag(from: NumberSelectRow, to: NumberSelectRow, group: Int, selecting: Bool)
}

/// 変更行の行番号選択の知らせを受けるもの。
@MainActor
public protocol SurfaceNumberSelectTarget: AnyObject {
  func surface(_ surface: any TextSurface, isNumberRowSelected row: NumberSelectRow, group: Int)
    -> Bool
  func surface(_ surface: any TextSurface, didSelectNumbers event: NumberSelectEvent)
}

/// 文書の行の区間 1 つの見え方——行 `line` から次の区間の始まりの前まで（最後の区間は最終行まで）。区間の始まりは差し込みの
/// 境と同じ規則で、面自身の編集で上の行に付いて動く。
public struct LineSpan: Equatable, Sendable {
  /// 区間の始まりの行。置く時点の文書の写しの行で書く。
  public var line: Int
  /// 行の型（`SurfacePresentation.lineStyles` の番号。nil なら型なし）。
  public var style: Int?
  /// 区間の始まりの行の「もう一方の番号」（2 列の面の左の列。区間の中の行 r は `otherNumber + (r − line)`。nil なら描かない）。
  public var otherNumber: Int?
  /// 区間の行の、行の頭の印の組（nil なら印を出さない）。引いて作る範囲は、同じ組の行の中に収まる。
  public var markGroup: Int?
  /// 行の上書き（`SurfacePresentation.lineOverrides` の番号。nil なら上書きなし）。
  public var override: Int?
  /// 操作ガターの塗り（`ActionGutter.fills` の番号。nil なら通常）。
  public var gutterFill: Int?
  /// 操作ガターのボタン組（区間の先頭行 `line` の 1 段目にのみ描く）。
  public var gutterButtons: GutterButtons?
  /// 行番号選択の組（nil なら通常のテキスト行選択）。
  public var numberSelectGroup: Int?

  public init(
    line: Int, style: Int? = nil, otherNumber: Int? = nil, markGroup: Int? = nil,
    override: Int? = nil, gutterFill: Int? = nil, gutterButtons: GutterButtons? = nil,
    numberSelectGroup: Int? = nil
  ) {
    self.line = line
    self.style = style
    self.otherNumber = otherNumber
    self.markGroup = markGroup
    self.override = override
    self.gutterFill = gutterFill
    self.gutterButtons = gutterButtons
    self.numberSelectGroup = numberSelectGroup
  }

  /// 自動合成の比較はモジュールの境を越えて展開されないため、`@inlinable` を付けて明示する。
  @inlinable
  public static func == (lhs: LineSpan, rhs: LineSpan) -> Bool {
    lhs.line == rhs.line && lhs.style == rhs.style && lhs.otherNumber == rhs.otherNumber
      && lhs.markGroup == rhs.markGroup && lhs.override == rhs.override
      && lhs.gutterFill == rhs.gutterFill && lhs.gutterButtons == rhs.gutterButtons
      && lhs.numberSelectGroup == rhs.numberSelectGroup
  }
}

/// 文書の行の境 1 つに置く差し込みの塊。
public struct RowInsertion: Equatable {
  /// 境——文書の行 `line`−1 の後（行 `line` の前。0 は先頭、行数なら最終行の後）。置く時点の文書の写しの行で書く（行の
  /// 印と同じ規約）。
  public var line: Int
  public var content: Content

  public enum Content: Equatable {
    /// 文書に無い行の列。面が出どころの行を本文と同じ字・出どころの役割の色・空白の点で描く（折り返す面では、本文と同じ
    /// 決まり・同じ幅で段に折り返す）が、選べず、写せず、当たらない。
    case lines([InsertedLine])
    /// 絵の差し込み。面は本文の区画の幅を渡して絵を問い、返った高さで並べ、本文と同じコマに描く
    /// （→ `SurfaceZone`）。
    case zone(SurfaceZone)
    /// 相手の面（面の並びの左右の面の区画のもう一方 → `StackSection.Body.pair`）に置いた絵の差し込みと同じ高さの空き（並列の diff の、
    /// スレッドの反対側）。高さは面が相手の絵の高さから解き、相手の絵の高さが変わった取引の中で揃える。相手が無い間と、
    /// 相手の面にその絵の差し込みが無い間は高さ 0。文書の行でも絵でもなく、表示の構成が当てる行の型の地
    /// （`SurfacePresentation.gapStyle`）のほかは何も描かず、選べず、当たらない。
    case gap(SurfaceZone)
    /// 行の境に置く非インタラクティブな全幅の飾り帯（`SurfacePresentation.rowBands` の番号）。
    case rowBand(Int)

    public static func == (lhs: Content, rhs: Content) -> Bool {
      switch (lhs, rhs) {
      case (.lines(let a), .lines(let b)): a == b
      case (.zone(let a), .zone(let b)): a === b
      case (.gap(let a), .gap(let b)): a === b
      case (.rowBand(let a), .rowBand(let b)): a == b
      default: false
      }
    }
  }

  public init(line: Int, content: Content) {
    self.line = line
    self.content = content
  }
}

/// 文書に無い行 1 つ——出どころ（`SurfaceRows.sources`）の行を指すか、何も指さない（字の無い詰め物）。2 列の面では、
/// `showsNumber` が真で出どころの行を指す行の左の列に、その行の番号（1 始まり）を描く。
public struct InsertedLine: Equatable, Sendable {
  /// 指す出どころの行（0 始まり。nil なら何も指さない）。
  public var line: Int?
  /// 出どころの添字（`SurfaceRows.sources` の番号。`line != nil` のとき有効）。
  public var source: Int
  /// 2 列の面の左の列に番号を描くか。
  public var showsNumber: Bool
  /// 行の型（`SurfacePresentation.lineStyles` の番号。nil なら型なし）。
  public var style: Int?
  /// 行の頭の印の組（nil なら印を出さない。出どころの行を指す行だけが出せる）。
  public var markGroup: Int?
  /// 行の上書き（`SurfacePresentation.lineOverrides` の番号。nil なら上書きなし）。
  public var override: Int?
  /// 操作ガターの塗り（`ActionGutter.fills` の番号。nil なら通常）。
  public var gutterFill: Int?
  /// 操作ガターのボタン組（その差し込み行の 1 段目に描く）。
  public var gutterButtons: GutterButtons?
  /// 行番号選択の組（nil なら選択不可。出どころの行を指す行だけが選択可能）。
  public var numberSelectGroup: Int?

  public init(
    line: Int? = nil, source: Int = 0, showsNumber: Bool = true, style: Int? = nil,
    markGroup: Int? = nil, override: Int? = nil, gutterFill: Int? = nil,
    gutterButtons: GutterButtons? = nil, numberSelectGroup: Int? = nil
  ) {
    self.line = line
    self.source = source
    self.showsNumber = showsNumber
    self.style = style
    self.markGroup = markGroup
    self.override = override
    self.gutterFill = gutterFill
    self.gutterButtons = gutterButtons
    self.numberSelectGroup = numberSelectGroup
  }

  /// 自動合成の比較はモジュールの境を越えて展開されないため、`@inlinable` を付けて明示する。
  @inlinable
  public static func == (lhs: InsertedLine, rhs: InsertedLine) -> Bool {
    lhs.line == rhs.line && lhs.source == rhs.source && lhs.showsNumber == rhs.showsNumber
      && lhs.style == rhs.style && lhs.markGroup == rhs.markGroup && lhs.override == rhs.override
      && lhs.gutterFill == rhs.gutterFill && lhs.gutterButtons == rhs.gutterButtons
      && lhs.numberSelectGroup == rhs.numberSelectGroup
  }
}
