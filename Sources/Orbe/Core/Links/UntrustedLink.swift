import Foundation
import UniformTypeIdentifiers

/// 外部入力に由来するリンク（端末出力の OSC 8・エディター面のコード本文・PR コメント本文など）。
/// 開く前に allow / confirm / block の 3 値で判定する（`decision`）。判定は URL 文字列・ローカル
/// host 名の集合・ファイルシステムの状態だけから決まる。PR コメントなどの本文リンクは、web とメールの URL だけを
/// 押せるリンクにする（`webURL`。URL 文字列だけから決まる）。URL ではなくパスで届くローカルファイル（ハーネスのログと回答の本文）は
/// `init(localPath:)` から同じ判定を通す。
///
/// ローカルファイルの危険はファイルの型ではなく Launch Services が選ぶ handler にある（拡張子の無い
/// 実行ファイルや `.command` は Terminal、`.py` は IDLE、`.jnlp` は JavaLauncher、`.fileloc` は中で
/// 参照した先に渡る）。
/// だから allow は「開き先」を伴い、Orbe が内容の家族ごとに開き先を決める。家族のどれでもないものは
/// allow に落ちず confirm になる。
struct UntrustedLink {
  enum BlockReason: Equatable {
    case malformed
    case unsafeCharacters
    case invalidWeb
    case remoteFile
    case inaccessibleFile
    case unsafeFile
  }

  /// allow の開き先。
  enum Target: Equatable {
    /// URL の既定アプリ（web・mail）。
    case url(URL)
    /// テキストファイル（`allowsFileLineFragment` 有効時の行指定を伴いうる）。実行しない。
    case text(URL, lines: LineTarget? = nil)
    /// ファイルの型で引いた既定アプリ（画像・PDF・音声/動画）。
    case typed(URL, UTType)
    /// Finder でフォルダ自身を開く。
    case folder(URL)
  }

  enum Decision: Equatable {
    /// Orbe が決めた開き先で開く。
    case allow(Target)
    /// 対象と開き先アプリを見せて人が決める。任意のアプリを起動できる scheme と、家族のどれでもないファイル。
    case confirm(URL)
    /// 開かず理由を示す。
    case block(BlockReason)
  }

  private enum Form {
    case url
    case localPath
  }

  let raw: String
  private let form: Form
  /// `file://` の host としてこのマシンを指すと認める名前（小文字）。空 host と `localhost` を常に含む。
  let localHosts: Set<String>
  /// `file://` のテキストファイルに対して `#L<行>`・`#L<開始>-L<終了>` のフラグメントを受理するか。
  let allowsFileLineFragment: Bool

  init(
    _ raw: String,
    localHosts: Set<String> = Self.machineHostNames(),
    allowsFileLineFragment: Bool = false
  ) {
    self.raw = raw
    form = .url
    self.localHosts = Set(localHosts.map { $0.lowercased() }).union(["", "localhost"])
    self.allowsFileLineFragment = allowsFileLineFragment
  }

  /// ローカルファイルの絶対パス。URL として解釈しないので、`#`・`?`・`%` もファイル名の文字として扱う。
  init(localPath: String) {
    raw = localPath
    form = .localPath
    localHosts = []
    allowsFileLineFragment = false
  }

  /// coreutils `ls`・ripgrep・fd・cargo は `file://<gethostname()>/path` を出すので、同じ取り方で得た
  /// このマシンの名前をローカルと認める。
  static func machineHostNames() -> Set<String> {
    var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
    guard gethostname(&buffer, buffer.count) == 0 else { return [] }
    return [String(cString: buffer)]
  }

  var decision: Decision {
    guard form == .url else { return localPathDecision }
    switch parsed {
    case .blocked(let reason): return .block(reason)
    case .url(let url, let scheme):
      if let web = Self.webDecision(url, scheme: scheme) { return web }
      return scheme == "file" ? fileDecision(url) : .confirm(url)
    }
  }

  /// web とメールの開き先——`decision` が `.allow(.url)` になる http・https・mailto の URL（ほかは nil）。scheme・host・
  /// 危ない字だけを見て、ファイルシステムを調べない（第三者の書いた本文のリンクを、組むたびに判定できる）。
  var webURL: URL? {
    guard case .url(let url, let scheme) = parsed,
      case .allow(.url(let allowed)) = Self.webDecision(url, scheme: scheme)
    else { return nil }
    return allowed
  }

  private enum Parsed {
    case url(URL, scheme: String)
    case blocked(BlockReason)
  }

  /// 危ない字を断ち、scheme のある URL に読む。
  private var parsed: Parsed {
    guard !raw.isEmpty else { return .blocked(.malformed) }

    // Foundation は制御・書式文字を URL として受け入れるが、UI はそれを改行・不可視・方向反転として
    // 描く。表示と実体が食い違う手口はパースの前に断つ。
    guard !raw.unicodeScalars.contains(where: Self.isUnsafeCharacter) else {
      return .blocked(.unsafeCharacters)
    }

    // `URL(string:)` は相対参照も受け入れる。後段が base に対して勝手に解決しないよう scheme を要求する。
    guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
      return .blocked(.malformed)
    }
    return .url(url, scheme: scheme)
  }

  /// http・https・mailto の判定（ほかの scheme は nil）。
  private static func webDecision(_ url: URL, scheme: String) -> Decision? {
    switch scheme {
    case "http", "https":
      // `https:relative` のような authority 無しは消費者ごとに解決が変わる。
      guard let host = url.host, !host.isEmpty else { return .block(.invalidWeb) }
      return .allow(.url(url))

    case "mailto":
      // 宛先は path に入る。素の `mailto:` でメールアプリに空の要求を送らない。
      guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
        !components.path.isEmpty
      else {
        return .block(.malformed)
      }
      return .allow(.url(url))

    default:
      return nil
    }
  }

  /// ダイアログに出す 1 行文字列。file の confirm は開く実体（`..`・symlink 解決後）のパス、それ以外は
  /// 元の文字列（block ではその理由——別ホスト・query 等——が見えるように）。
  func displayString(for decision: Decision) -> String {
    if case .confirm(let url) = decision, url.isFileURL { return Self.visualized(url.path) }
    return Self.visualized(raw)
  }

  /// block の「リンクをコピー」が置く文字列。file はローカルのパス（ホスト名が変わった直後に自分の
  /// ファイルが別ホストと判定されたときの逃げ道）、それ以外は元の文字列。
  var copyString: String {
    guard let url = URL(string: raw), url.isFileURL else { return Self.visualized(raw) }
    return Self.visualized((Self.canonicalFileURL(url) ?? url.standardizedFileURL).path)
  }

  /// 危険文字 1 スカラーを `\u{XXXX}` 表記へ変換する（ホバープレビューと確認ダイアログの単一ソース）。
  static func escapeUnsafe(_ scalar: Unicode.Scalar) -> String {
    String(format: "\\u{%04X}", scalar.value)
  }

  /// 不可視文字を `\u{XXXX}` に可視化する。
  private static func visualized(_ text: String) -> String {
    var result = ""
    result.unicodeScalars.reserveCapacity(text.unicodeScalars.count)
    for scalar in text.unicodeScalars {
      if isUnsafeCharacter(scalar) {
        result += escapeUnsafe(scalar)
      } else {
        result.unicodeScalars.append(scalar)
      }
    }
    return result
  }

  private var localPathDecision: Decision {
    guard raw.hasPrefix("/") else { return .block(.malformed) }
    guard !raw.unicodeScalars.contains(where: Self.isUnsafeCharacter) else {
      return .block(.unsafeCharacters)
    }
    return Self.entityDecision(URL(fileURLWithPath: raw))
  }

  private func fileDecision(_ url: URL) -> Decision {
    // query はファイルシステム上の対象を指さない。fragment はオプトイン時のテキスト行指定のみ受理する。
    guard url.isFileURL, url.query(percentEncoded: true) == nil else { return .block(.malformed) }
    let lines: LineTarget?
    if let fragment = url.fragment(percentEncoded: true) {
      guard allowsFileLineFragment, let parsed = LineTarget.parse(fragment) else {
        return .block(.malformed)
      }
      lines = parsed
    } else {
      lines = nil
    }
    guard localHosts.contains((url.host ?? "").lowercased()) else { return .block(.remoteFile) }
    let family = Self.entityDecision(url)
    guard let lines, family != .block(.inaccessibleFile) else { return family }
    guard case .allow(.text(let targetURL, _)) = family else { return .block(.malformed) }
    return .allow(.text(targetURL, lines: lines))
  }

  /// ファイル URL の実体を確かめ、内容の家族で開き先を決める。
  private static func entityDecision(_ url: URL) -> Decision {
    // 元の綴りではなく実体で判定する。`..` と symlink を畳み、無害そうな名前の裏の実行ファイルを見逃さない。
    guard let canonical = canonicalFileURL(url) else { return .block(.inaccessibleFile) }
    let values: URLResourceValues
    do {
      values = try canonical.resourceValues(forKeys: [
        .contentTypeKey, .isDirectoryKey, .isPackageKey, .isRegularFileKey,
      ])
    } catch {
      return .block(.inaccessibleFile)
    }
    let isDirectory = values.isDirectory == true
    guard isDirectory || values.isRegularFile == true else { return .block(.inaccessibleFile) }
    return familyDecision(
      canonical, type: values.contentType ?? .data, isDirectory: isDirectory,
      isPackage: values.isPackage == true)
  }

  /// 実在する通常ファイル／ディレクトリを内容の家族に振り分け、開き先を決める。
  private static func familyDecision(
    _ canonical: URL, type: UTType, isDirectory: Bool, isPackage: Bool
  ) -> Decision {
    // 判定順は家族の包含関係で決まる: `.js` は executable にも text にも準拠し、`.svg` は image にも
    // text にも準拠する。実行形式・音声/動画の判定より前に中身判定を置くのは、拡張子の無いシェル
    // スクリプトが実行ビットで unix 実行形式の型に、`.ts` の TypeScript が MPEG-2 TS の型になるため
    // （中身がテキストなら編集対象で、実行も再生もしない）。
    if forwardingTypes.contains(where: type.conforms(to:)) { return .block(.unsafeFile) }
    if canonical.pathExtension.lowercased() == editorWorkspaceExtension {
      return .confirm(canonical)
    }
    if visualTypes.contains(where: type.conforms(to:)) { return .allow(.typed(canonical, type)) }
    if type.conforms(to: .text) { return .allow(.text(canonical)) }
    if !isDirectory,
      contentDecidedTypes.contains(where: type.conforms(to:)) || hasNoDeclaredType(type),
      looksLikeText(canonical)
    {
      return .allow(.text(canonical))
    }
    if type.conforms(to: .audiovisualContent) { return .allow(.typed(canonical, type)) }
    if executableTypes.contains(where: type.conforms(to:)) { return .block(.unsafeFile) }
    if isDirectory, !isPackage { return .allow(.folder(canonical)) }
    return .confirm(canonical)
  }

  /// `..` と symlink を全部畳んだ実体。存在しなければ nil。Foundation の symlink 解決は `/private` を
  /// 剥がして `/tmp`・`/etc` 自身を symlink のまま残すので、realpath(3) で畳む。
  private static func canonicalFileURL(_ url: URL) -> URL? {
    guard let resolved = realpath(url.standardizedFileURL.path, nil) else { return nil }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved))
  }

  /// 中身が別の対象を指す転送ファイル（`.webloc`・`.fileloc`・`.url`・Finder エイリアス等）。開かない。
  private static let forwardingTypes: [UTType] =
    [.internetLocation, UTType("public.stored-url"), .aliasFile].compactMap { $0 }

  /// VS Code 系エディタのワークスペース。中身はテキストだが、エディタはワークスペースとして開き、
  /// Cursor 等は信頼の確認なしにその中のタスクを自動実行する。中身判定より前に confirm へ回す。
  private static let editorWorkspaceExtension = "code-workspace"

  /// アプリ・実行形式（`.app`・unix 実行形式・`.dylib`・`.jar`・`.exe` 等）。中身がテキストでない限り開かない。
  private static let executableTypes: [UTType] = [.application, .executable]

  /// 型だけでは開き先を決めない家族。実行形式と音声/動画は、拡張子の衝突（`.ts`）や実行ビットで
  /// テキストがこの型を名乗るので、中身がテキストならエディタに向ける。
  private static let contentDecidedTypes: [UTType] = [.executable, .audiovisualContent]

  /// 型だけで開き先が決まる家族（画像・PDF）。`.svg` はテキストにも準拠するが画像として扱う。
  private static let visualTypes: [UTType] = [.image, .pdf]

  /// macOS が型を知らないファイル（`.zig`・`.rs`・`.env` 等は動的な型、Dockerfile 等の拡張子無しは
  /// 素のデータ型になる）。型が無いので中身で判定する。
  private static func hasNoDeclaredType(_ type: UTType) -> Bool {
    type.isDynamic || type == .data
  }

  private static let sniffLength = 8 * 1024

  /// 先頭 8 KiB が NUL を含まない UTF-8 ならテキストと見なす。
  private static func looksLikeText(_ url: URL) -> Bool {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
    let data: Data
    do {
      data = try handle.read(upToCount: sniffLength) ?? Data()
    } catch {
      return false
    }
    guard !data.contains(0) else { return false }
    if data.count < sniffLength { return String(data: data, encoding: .utf8) != nil }
    // 切れ目が多バイト列の途中に当たりうるので、末尾 3 バイトまでは削って読み直す。
    return (0...3).contains { String(data: data.dropLast($0), encoding: .utf8) != nil }
  }

  /// 表示と実体を食い違わせうる scalar。列挙ではなく Unicode の性質で断つ: 一般カテゴリが
  /// Other（制御・書式・私用・未割当・サロゲート）か Separator（U+0020 を除く空白・行・段落区切り）、
  /// または Default_Ignorable（ソフトハイフン・異体字セレクタ・結合書記素接合子・タグ文字等）。
  static func isUnsafeCharacter(_ scalar: Unicode.Scalar) -> Bool {
    if scalar == " " { return false }
    let properties = scalar.properties
    if properties.isDefaultIgnorableCodePoint { return true }
    switch properties.generalCategory {
    case .control, .format, .privateUse, .surrogate, .unassigned,
      .spaceSeparator, .lineSeparator, .paragraphSeparator:
      return true
    default:
      return false
    }
  }
}

extension UntrustedLink {
  enum LineTarget: Equatable, Sendable {
    /// 1 起算の単一行（`#L10`）。
    case line(Int)
    /// 1 起算の閉区間（`#L10-L20`、`lowerBound <= upperBound`）。
    case range(ClosedRange<Int>)

    /// パーセント符号化前の生フラグメント（`url.fragment(percentEncoded: true)`）を厳格に解析する。
    /// `#L<正の整数>` または `#L<開始>-L<終了>`（先頭ゼロ不可・ASCII 数字のみ・`開始 <= 終了`）のみ受理する。
    static func parse(_ fragment: String) -> LineTarget? {
      guard fragment.hasPrefix("L") else { return nil }
      let rest = fragment.dropFirst()
      if let dash = rest.firstIndex(of: "-") {
        let startPart = rest[..<dash]
        let afterDash = rest[rest.index(after: dash)...]
        guard afterDash.hasPrefix("L") else { return nil }
        let endPart = afterDash.dropFirst()
        guard let start = positiveLineNumber(startPart),
          let end = positiveLineNumber(endPart),
          start <= end
        else { return nil }
        return .range(start...end)
      }
      guard let line = positiveLineNumber(rest) else { return nil }
      return .line(line)
    }

    /// `parse` が受理する形のフラグメント（`#` は含まない）。
    var fragment: String {
      switch self {
      case .line(let line): "L\(line)"
      case .range(let range): "L\(range.lowerBound)-L\(range.upperBound)"
      }
    }

    /// 1 以上の行番号（先頭ゼロ不可・ASCII 数字のみ）。
    static func positiveLineNumber(_ part: Substring) -> Int? {
      guard !part.isEmpty, let first = part.unicodeScalars.first, first >= "1", first <= "9",
        part.unicodeScalars.allSatisfy({ $0 >= "0" && $0 <= "9" })
      else { return nil }
      return Int(part)
    }
  }
}
