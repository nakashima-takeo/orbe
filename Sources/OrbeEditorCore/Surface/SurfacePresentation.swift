import AppKit

/// 面の表示の構成（→ `TextSurface.setPresentation`）。面を作るときの見え方（字・行高・色・俯瞰の寸法）とは別に、面の
/// 生涯の途中でも置き直せる。置かなければ `code`。
///
/// 行番号の列は左から 頭の列｜番号の列（1 か 2）｜git の印の列｜記号の列 で、その右が本文。頭の列は、行の頭の印
/// （`leadingMark`）を持つ構成だけが持つ。
public struct SurfacePresentation: Equatable {
  /// ミニマップを出すか。出さない面は、右列が縦スクロールバーだけになる。差し込み（`SurfaceRows`）を受け付けられるのも、
  /// 面の並び（`SurfaceStack`）に載せられるのも、出さない面だけ。
  public var showsMinimap: Bool
  /// 番号の列の数（1 か 2）。2 なら左の列に「もう一方の番号」（`LineSpan.otherNumber`・差し込んだ行が指す出どころの行の
  /// 番号）、右の列に文書の行の番号を描く。1 なら文書の行の番号だけを描く（差し込んだ行には描かない）。
  public var numberColumns: Int
  /// 文書の行の番号（自分の番号の列。2 列なら右の列）を描くか。描かない面でも、2 列の左の列の「もう一方の番号」
  /// （`LineSpan.otherNumber`・差し込んだ行が指す出どころの行の番号）は描く。文書の行が存在しない行（diff の版が無い側の
  /// 面の空の行）の面だけが、描かない。
  public var numbersOwnLines: Bool
  /// 番号の列 1 つの最小の幅と、番号の右端から列の右端までの余白（pt。nil なら面を作ったときの見え方の値）。最大の番号が
  /// 収まらなければ列は広がる。
  public var numberWidth: CGFloat?
  public var numberTrailing: CGFloat?
  /// 記号の列の幅（pt。0 なら列を持たない）。行の型の記号（`LineStyle.sign`）をここに描く。
  public var signWidth: CGFloat
  /// git の印の列を持つか。持たない面は列の幅が 0 で、印を描かない（スクロールバーにも描かない）。
  public var showsMarks: Bool
  /// 行の型。文書の行の区間（`LineSpan.style`）と差し込んだ行（`InsertedLine.style`）が番号で指す。
  public var lineStyles: [LineStyle]
  /// 行の上書き。文書の行の区間（`LineSpan.override`）と差し込んだ行（`InsertedLine.override`）と、行の頭の印を引いている
  /// 範囲（`LeadingMark.dragOverride`）が番号で指す。
  public var lineOverrides: [LineOverride]
  /// 字の範囲の見え方。範囲（`SurfaceCharacters.Span.style`）が番号で指す。
  public var characterStyles: [CharacterStyle]
  /// 行の頭の印の見え方（nil なら頭の列を持たず、印を出さない）。
  public var leadingMark: LeadingMark?
  /// 面が、相手の面と行を揃えるために作る空きに当てる行の型（`lineStyles` の番号。nil なら何も
  /// 塗らない）。当てる先は、項目の高さのうち段の数を超える分（字の無い段）と、相手と同じ高さの空き
  /// （`RowInsertion.Content.gap`）。塗るのは型の地だけ。
  public var gapStyle: Int?
  /// 畳みの帯の見え方（nil なら帯を出さず、畳んだ行は高さ 0）。
  public var foldBand: FoldBand?
  /// 行の境に置く非インタラクティブな全幅の飾り帯（`RowInsertion.Content.rowBand` が番号で指す）。
  public var rowBands: [RowBand]
  /// 操作ガターの見え方（nil なら持たない）。
  public var actionGutter: ActionGutter?
  /// 選択可能な行番号列のホバー背景色（nil ならホバー背景を出さない）。
  public var numberSelectHover: NSColor?
  /// 行番号ドラッグ選択中のプレビューに当てる行の上書き（`lineOverrides` の番号。nil なら番号列のホバー色のみ）。
  public var numberSelectDragOverride: Int?
  /// 本文でリンクとして検出するスキーム群（既定は `http(s)://` と `file://` の両方）。
  public var linkSchemes: LinkDetector.Schemes

  public init(
    showsMinimap: Bool = true, numberColumns: Int = 1, numbersOwnLines: Bool = true,
    numberWidth: CGFloat? = nil,
    numberTrailing: CGFloat? = nil, signWidth: CGFloat = 0, showsMarks: Bool = true,
    lineStyles: [LineStyle] = [], lineOverrides: [LineOverride] = [],
    characterStyles: [CharacterStyle] = [], leadingMark: LeadingMark? = nil, gapStyle: Int? = nil,
    foldBand: FoldBand? = nil,
    rowBands: [RowBand] = [], actionGutter: ActionGutter? = nil,
    numberSelectHover: NSColor? = nil, numberSelectDragOverride: Int? = nil,
    linkSchemes: LinkDetector.Schemes = .all
  ) {
    precondition(numberColumns == 1 || numberColumns == 2, "番号の列は 1 か 2")
    self.showsMinimap = showsMinimap
    self.numberColumns = numberColumns
    self.numbersOwnLines = numbersOwnLines
    self.numberWidth = numberWidth
    self.numberTrailing = numberTrailing
    self.signWidth = signWidth
    self.showsMarks = showsMarks
    self.lineStyles = lineStyles
    self.lineOverrides = lineOverrides
    self.characterStyles = characterStyles
    self.leadingMark = leadingMark
    self.gapStyle = gapStyle
    self.foldBand = foldBand
    self.rowBands = rowBands
    self.actionGutter = actionGutter
    self.numberSelectHover = numberSelectHover
    self.numberSelectDragOverride = numberSelectDragOverride
    self.linkSchemes = linkSchemes
  }

  /// コードの面の構成。
  public static var code: SurfacePresentation { SurfacePresentation() }
}

/// 行または帯の左端に引く縦のバー（pt）。行番号の列の幅は変えず、左端から内側に描く。色は名前つき（dynamic）の NSColor。
public struct LeadingBar: Equatable {
  public var width: CGFloat
  public var color: NSColor

  public init(width: CGFloat, color: NSColor) {
    self.width = width
    self.color = color
  }
}

/// 行の型——行の見え方。色は名前つき（dynamic）の NSColor を渡し、外観は面が描くときに解く。面は型の意味（追加・削除・
/// 詰め物）を知らない。字は型に依らず構文の色で描く（字の範囲の中だけ、`CharacterStyle` の色に替わる）。
public struct LineStyle: Equatable {
  /// 行の地（行番号の列の左端から面の右端——縦スクロールバーの列の下——まで）。
  public var background: LineBackground?
  /// 行の地・斜線の模様・字の無い段の空きの下に敷く単色の下地（nil なら敷かない）。
  public var underlay: NSColor?
  /// 行の左端に引く縦のバー（行番号の列の幅は変えない。折り返した行の全段と字の無い段にも通す）。
  public var leadingBar: LeadingBar?
  /// 記号の列に描く字と、その色（色が無ければ行番号の色）。
  public var sign: String?
  public var signColor: NSColor?

  public init(
    background: LineBackground? = nil, underlay: NSColor? = nil, leadingBar: LeadingBar? = nil,
    sign: String? = nil, signColor: NSColor? = nil
  ) {
    self.background = background
    self.underlay = underlay
    self.leadingBar = leadingBar
    self.sign = sign
    self.signColor = signColor
  }
}

/// 行の地——単色か、斜線の模様かの、どちらか 1 つ（地の色の上に斜線を重ねる地は無い）。
public enum LineBackground: Equatable {
  case color(NSColor)
  /// 右上がりの斜線（45 度）。地は塗らない。`width` は線の太さ、`spacing` は線から次の線までの間隔で、どちらも線に直角の
  /// 向きに測る（pt）。模様は、縦は本文の縦の位置に、横は面の左端に付く——スクロールすると本文と一緒に動き、上下に続く
  /// 行で線がつながる。
  case hatch(color: NSColor, width: CGFloat, spacing: CGFloat)
}

/// 行の上書き——行の型（地と記号）とは別に、行の地・重ね塗り・行番号列の背景と文字色・頭の線の色を替える（記号は行の型のまま）。
/// 色は名前つき（dynamic）の NSColor を渡す。nil の欄は行の型と既定のまま。
public struct LineOverride: Equatable {
  /// 行の地（行の型の地の代わり）。
  public var background: NSColor?
  /// 行の地の上に重ねる背景色（行の型の地を消さずに重ねる）。
  public var overlay: NSColor?
  /// 行番号列全面の背景色。
  public var numberBackground: NSColor?
  /// 行番号の文字色。
  public var numberColor: NSColor?
  /// 頭の線の色（印を出せる行の線の、頭の印の色の代わり）。
  public var markColor: NSColor?

  public init(
    background: NSColor? = nil, overlay: NSColor? = nil, numberBackground: NSColor? = nil,
    numberColor: NSColor? = nil, markColor: NSColor? = nil
  ) {
    self.background = background
    self.overlay = overlay
    self.numberBackground = numberBackground
    self.numberColor = numberColor
    self.markColor = markColor
  }
}

/// 行の頭の印——行番号の列の左端に足す頭の列に、印を出せる行（`LineSpan`・`InsertedLine` の `markGroup` を持つ行）の左端の
/// 線をいつも描き、ポインタが乗った行に絵（＋）を出す。絵を押せば、その行を受け手（`SurfaceRows.leadingMarkTarget`）へ
/// 知らせ、押したまま上下へ引けば、押した行と同じ組の行までを範囲にして、離したときに範囲を知らせる。絵は行の上端から行
/// 1 つ分の高さの縦の中央・頭の列の左右の中央に置き、外観と倍率で面が描くので、名前つき（dynamic）の色で描く。絵は
/// 同一性で比べるので、同じ見え方には同じ参照を渡す。
public struct LeadingMark: Equatable {
  /// 頭の列の幅と、線の幅（pt）と色。
  public var width: CGFloat
  public var lineWidth: CGFloat
  public var lineColor: NSColor
  /// 絵の大きさ（pt）と絵。
  public var size: CGSize
  public var image: NSImage
  /// 引いている範囲の行に当てる行の上書き（`SurfacePresentation.lineOverrides` の番号）。
  public var dragOverride: Int?

  public init(
    width: CGFloat, lineWidth: CGFloat, lineColor: NSColor, size: CGSize, image: NSImage,
    dragOverride: Int?
  ) {
    self.width = width
    self.lineWidth = lineWidth
    self.lineColor = lineColor
    self.size = size
    self.image = image
    self.dragOverride = dragOverride
  }
}

/// 畳みの帯——空でない畳み（`SurfaceRows.folds`）1 つにつき、畳みの最初の行の位置（同じ境に置いた差し込みの下）に、面の幅
/// いっぱいに出す横長の表示。帯は畳みの高さを占め、地・上下の線・字とアイコン（`label`）の決まった形で、面が見えている
/// 帯だけを描く。重なりは行の型の地の上で、本文の字・行番号の字・縦スクロールバーの下。ポインタが乗った帯は、ホバーの地と
/// 色で描く——相手どうしの 2 面では、どちらかの面でポインタが乗った帯と同じ添字の畳みの帯を、両方の面で描く。
/// 帯の全体が 1 つの押せる場所で、押して同じ帯の上で離せば、畳みの受け手へ知らせる（→ `SurfaceFoldTarget`）。色は名前つき
/// （dynamic）の NSColor を渡し、外観は面が描くときに解く。
public struct FoldBand: Equatable {
  /// 帯の高さ（pt）。
  public var height: CGFloat
  /// 地と、ポインタが乗った帯の地。
  public var background: NSColor
  public var hoverBackground: NSColor
  /// 帯の上端と下端の内側に引く線の色と太さ（pt）。
  public var lineColor: NSColor
  public var lineWidth: CGFloat
  /// 字とアイコン（nil なら地と線だけ）。
  public var label: FoldBandLabel?

  public init(
    height: CGFloat, background: NSColor, hoverBackground: NSColor, lineColor: NSColor,
    lineWidth: CGFloat, label: FoldBandLabel?
  ) {
    self.height = height
    self.background = background
    self.hoverBackground = hoverBackground
    self.lineColor = lineColor
    self.lineWidth = lineWidth
    self.label = label
  }
}

/// 帯の字とアイコン——帯の左端から `leading` の所に、縦の中央にアイコン、その右に `spacing` を空けて、畳んだ行の数から作る
/// 文言を 1 行（帯の縦の中央の基線）に描く。アイコンの画像は外観と倍率で面が描くので、名前つき（dynamic）の色で描く。
/// 画像と文言は同一性で比べるので、同じ見え方には同じ参照を渡す。
public struct FoldBandLabel: Equatable {
  public var leading: CGFloat
  /// アイコンの一辺（pt）と画像（ポインタが乗った帯の画像）。
  public var imageSize: CGFloat
  public var image: NSImage
  public var hoverImage: NSImage
  public var spacing: CGFloat
  /// 字の書体と色（ポインタが乗った帯の色）と文言。
  public var font: NSFont
  public var color: NSColor
  public var hoverColor: NSColor
  public var text: FoldBandText

  public init(
    leading: CGFloat, imageSize: CGFloat, image: NSImage, hoverImage: NSImage, spacing: CGFloat,
    font: NSFont, color: NSColor, hoverColor: NSColor, text: FoldBandText
  ) {
    self.leading = leading
    self.imageSize = imageSize
    self.image = image
    self.hoverImage = hoverImage
    self.spacing = spacing
    self.font = font
    self.color = color
    self.hoverColor = hoverColor
    self.text = text
  }
}

/// 帯の文言——畳んだ行の数から作る。面は描画スレッドから呼ぶ。
public final class FoldBandText: Equatable, Sendable {
  public let make: @Sendable (Int) -> String

  public init(_ make: @escaping @Sendable (Int) -> String) {
    self.make = make
  }

  public static func == (lhs: FoldBandText, rhs: FoldBandText) -> Bool { lhs === rhs }
}

/// 行の境に置く非インタラクティブな全幅の飾り帯（ステップ見出し・ブロック下端線など）。
/// 単一面では面の幅いっぱい、並列では左右の面と中央の境の線を跨いだ全幅 1 本で描く。
/// 色は名前つき（dynamic）の NSColor を渡し、外観は描くときに解く。アイコン画像は同一性で比べる。
public struct RowBand: Equatable {
  /// 帯の高さ（pt）。
  public var height: CGFloat
  public var background: NSColor
  /// 上端の内側に引く線（nil なら引かない）。
  public var topLine: BandLine?
  /// 左端に引く縦のバー（nil なら引かない）。
  public var leadingBar: LeadingBar?
  /// 左側の見出し（任意アイコン・主見出し・任意副題）。
  public var leading: Leading?
  /// 右端の注記（左見出しとの間隔が 8pt 未満なら省略する）。
  public var trailing: Trailing?

  public struct Dash: Equatable, Sendable {
    public var on: CGFloat
    public var off: CGFloat

    public init(on: CGFloat, off: CGFloat) {
      self.on = on
      self.off = off
    }
  }

  public struct BandLine: Equatable {
    public var color: NSColor
    public var width: CGFloat
    /// 水平破線（線と空きの長さ、pt。nil は実線）。
    public var dash: Dash?

    public init(color: NSColor, width: CGFloat, dash: Dash? = nil) {
      self.color = color
      self.width = width
      self.dash = dash
    }
  }

  public struct Label: Equatable {
    public var text: String
    public var font: NSFont
    public var color: NSColor

    public init(text: String, font: NSFont, color: NSColor) {
      self.text = text
      self.font = font
      self.color = color
    }
  }

  public struct Icon: Equatable {
    public var image: NSImage
    public var size: CGFloat
    public var spacing: CGFloat

    public init(image: NSImage, size: CGFloat, spacing: CGFloat) {
      self.image = image
      self.size = size
      self.spacing = spacing
    }

    public static func == (lhs: Icon, rhs: Icon) -> Bool {
      lhs.image === rhs.image && lhs.size == rhs.size && lhs.spacing == rhs.spacing
    }
  }

  public struct Subtitle: Equatable {
    public var label: Label
    public var spacing: CGFloat

    public init(label: Label, spacing: CGFloat) {
      self.label = label
      self.spacing = spacing
    }
  }

  public struct Leading: Equatable {
    public var inset: CGFloat
    public var icon: Icon?
    public var title: Label
    public var subtitle: Subtitle?

    public init(inset: CGFloat, icon: Icon? = nil, title: Label, subtitle: Subtitle? = nil) {
      self.inset = inset
      self.icon = icon
      self.title = title
      self.subtitle = subtitle
    }
  }

  public struct Trailing: Equatable {
    public var inset: CGFloat
    public var label: Label

    public init(inset: CGFloat, label: Label) {
      self.inset = inset
      self.label = label
    }
  }

  public init(
    height: CGFloat, background: NSColor, topLine: BandLine? = nil, leadingBar: LeadingBar? = nil,
    leading: Leading? = nil, trailing: Trailing? = nil
  ) {
    self.height = height
    self.background = background
    self.topLine = topLine
    self.leadingBar = leadingBar
    self.leading = leading
    self.trailing = trailing
  }
}
