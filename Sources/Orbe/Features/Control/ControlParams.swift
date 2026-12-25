import Foundation
import OrbeJobCore

/// 引数の型。動詞の表の行が受ける鍵ごとに持ち、読み手はこの型で値を確かめる。
indirect enum ControlParamType: Equatable {
  /// 整数。真偽値は受けない（JSONSerialization は true / false も NSNumber に載せ `as? Int` を通す）。
  case int
  case bool
  case string
  case strings
  /// JSON オブジェクトの配列。中身はそのオブジェクトを読む持ち主が自分の欄で照らす。
  case objects
  /// workspace の ID（`Workspace.id` の UUID の文字列。大文字小文字を問わない）。省略は動詞の既定の workspace を指すので、
  /// 型違いを省略と読むと別の workspace を触る。今の workspace に解くのは target の側（無ければ -32004）。
  case workspaceId
  /// ジョブの実行の ID（UUID の文字列。大文字小文字を問わない）。
  case runId
  /// UTC オフセットの付いた日時の文字列。
  case dateTime
  /// 絶対パスの文字列。相対パスの基準（呼び出し元の cwd）は要求に載らないので、相対パスと `~` 始まりは拒否する。
  case absolutePath
  /// JSON の値なら何でも（値の検証は受け手が持つ）。
  case any
  /// 数値を書き換えずに読む JSON の値（値の検証は受け手が持つ）。`any` が使う `JSONSerialization` は、小数を近い別の値にする。
  case json
  /// オブジェクトだけを受ける `json`。
  case jsonObject
  /// `null` で外せる値。鍵が無いのは省略で、`null` とは別。
  case clearable(ControlParamType)
}

/// JSON の `null` に当たる「外す」を、値の指定と区別して運ぶ。
enum ClearableValue<Value> {
  case set(Value)
  case clear
}

/// 動詞の引数の読み手。動詞の表の行（受ける鍵と型）から作り、行に無い鍵があれば作れない（`unknown <鍵>`）。値は読むときに
/// 行の型で確かめ、違えば `invalid <鍵>`——どの動詞も型違いを省略と同じに読まない。ハンドラは引数をここからだけ読み、宛先の
/// 解決と値の確かめより先に全部読む。行に無い鍵を読むのはプログラムの誤り（テストの中で落ちる）。
struct ControlParams {
  private let values: [String: Any]
  private let types: [String: ControlParamType]
  /// `json` と `jsonObject` の引数の値。
  private let jsonValues: [String: JSONValue]
  /// 入れ子のオブジェクトの欄の場所の前置き（`chain[0].`）。
  private let prefix: String

  init(
    _ values: [String: Any], accepting types: [String: ControlParamType],
    jsonValues: [String: JSONValue] = [:], prefix: String = ""
  ) throws(ControlError) {
    if let unknown = values.keys.sorted().first(where: { types[$0] == nil }) {
      throw ControlError(code: -32602, message: "unknown \(prefix)\(unknown)")
    }
    self.values = values
    self.types = types
    self.jsonValues = jsonValues
    self.prefix = prefix
  }

  /// 要求の封筒が持つ鍵。
  private static let envelopeKeys: Set = ["jsonrpc", "id", "method", "params"]

  /// 要求の `params`（省いた要求は引数なし）から作る。封筒の知らない鍵も断る（書き損じた `params` を省略と読まない）。
  /// `line` は要求の行で、`json` か `jsonObject` の引数を受けるときだけ読む。
  init(
    request: [String: Any], line: Data, accepting types: [String: ControlParamType]
  ) throws(ControlError) {
    if let unknown = request.keys.sorted().first(where: { !Self.envelopeKeys.contains($0) }) {
      throw ControlError(code: -32602, message: "unknown \(unknown)")
    }
    let values: [String: Any]
    switch request["params"] {
    case nil: values = [:]
    case let object as [String: Any]: values = object
    default: throw ControlError(code: -32602, message: "invalid params")
    }
    let readsJSON = types.values.contains { $0 == .json || $0 == .jsonObject }
    let jsonValues = readsJSON ? try Self.jsonValues(line) : [:]
    try self.init(values, accepting: types, jsonValues: jsonValues)
  }

  private static func jsonValues(_ line: Data) throws(ControlError) -> [String: JSONValue] {
    let request: JSONValue
    do { request = try JSONValue(json: line, outerNest: JSONValue.messageNest) } catch {
      throw ControlError(code: -32602, message: "invalid params: \(error.reason)")
    }
    guard case .object(let envelope) = request, case .object(let params)? = envelope["params"]
    else { return [:] }
    return params
  }

  func missing(_ key: String) -> ControlError {
    ControlError(code: -32602, message: "missing \(prefix)\(key)")
  }

  /// `guidance` は受け付ける値の案内（`pass workingTree or staged`）。
  func invalid(_ key: String, _ guidance: String? = nil) -> ControlError {
    let place = "\(prefix)\(key)"
    return ControlError(
      code: -32602, message: guidance.map { "invalid \(place): \($0)" } ?? "invalid \(place)")
  }

  // MARK: - 読み

  func int(_ key: String) throws(ControlError) -> Int { try required(key, optionalInt(key)) }
  func optionalInt(_ key: String) throws(ControlError) -> Int? { try read(key, .int, Self.asInt) }
  func optionalInt(
    _ key: String, in range: ClosedRange<Int>
  ) throws(ControlError) -> Int? {
    guard let value = try optionalInt(key) else { return nil }
    guard range.contains(value) else {
      throw invalid(key, "pass \(range.lowerBound) to \(range.upperBound)")
    }
    return value
  }

  func int(_ key: String, within limit: IntLimit) throws(ControlError) -> Int {
    try optionalInt(key, in: limit.range) ?? limit.defaultValue
  }

  func optionalBool(_ key: String) throws(ControlError) -> Bool? {
    try read(key, .bool, Self.asBool)
  }
  func clearableBool(_ key: String) throws(ControlError) -> ClearableValue<Bool>? {
    try clearable(key, .bool, Self.asBool)
  }

  func string(_ key: String) throws(ControlError) -> String {
    try required(key, optionalString(key))
  }
  func optionalString(_ key: String) throws(ControlError) -> String? {
    try read(key, .string) { $0 as? String }
  }

  func strings(_ key: String) throws(ControlError) -> [String] {
    try required(key, optionalStrings(key))
  }
  func optionalStrings(_ key: String) throws(ControlError) -> [String]? {
    try read(key, .strings) { $0 as? [String] }
  }

  func clearableObjects(_ key: String) throws(ControlError) -> ClearableValue<[[String: Any]]>? {
    try clearable(key, .objects) { $0 as? [[String: Any]] }
  }

  /// 型を問わない値（`null` も値）。
  func value(_ key: String) throws(ControlError) -> Any {
    try required(key, read(key, .any) { $0 })
  }

  func optionalJson(_ key: String) -> JSONValue? {
    assert(types[key] == .json, "\(prefix)\(key) is not a json argument here")
    return jsonValues[key]
  }

  func jsonObject(_ key: String) throws(ControlError) -> [String: JSONValue] {
    try required(key, optionalJsonObject(key))
  }
  func optionalJsonObject(_ key: String) throws(ControlError) -> [String: JSONValue]? {
    assert(types[key] == .jsonObject, "\(prefix)\(key) is not a json object argument here")
    guard let value = jsonValues[key] else { return nil }
    guard case .object(let fields) = value else { throw invalid(key, "must be an object") }
    return fields
  }

  private static let workspaceKey = "workspaceId"

  func workspaceId() throws(ControlError) -> UUID {
    try required(Self.workspaceKey, optionalWorkspaceId())
  }
  func optionalWorkspaceId() throws(ControlError) -> UUID? {
    try read(Self.workspaceKey, .workspaceId, Self.asUUID)
  }

  func runId() throws(ControlError) -> UUID {
    try required("runId", read("runId", .runId, Self.asUUID))
  }

  func dateTime(_ key: String) throws(ControlError) -> Date {
    let text = try required(key, read(key, .dateTime) { $0 as? String })
    guard let date = Date(offsetDateTime: text) else {
      throw invalid(key, Date.offsetDateTimeRule)
    }
    return date
  }

  func absolutePath(_ key: String) throws(ControlError) -> String {
    try required(key, optionalAbsolutePath(key))
  }
  func optionalAbsolutePath(_ key: String) throws(ControlError) -> String? {
    guard let path = try read(key, .absolutePath, { $0 as? String }) else { return nil }
    guard Self.isAbsolutePath(path) else { throw invalid(key, "must be an absolute path") }
    return path
  }

  /// `/` で始まり、制御文字（U+0000〜U+001F・U+007F）を含まない。ファイルシステムには触れない。
  private static func isAbsolutePath(_ text: String) -> Bool {
    text.utf8.first == 0x2F
      && !text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }

  private func required<T>(_ key: String, _ value: T?) throws(ControlError) -> T {
    guard let value else { throw missing(key) }
    return value
  }

  private func read<T>(_ key: String, _ type: ControlParamType, _ cast: (Any) -> T?)
    throws(ControlError) -> T?
  {
    assert(types[key] == type, "\(prefix)\(key) is not a \(type) argument here")
    guard let raw = values[key] else { return nil }
    guard let value = cast(raw) else { throw invalid(key) }
    return value
  }

  private func clearable<T>(_ key: String, _ type: ControlParamType, _ cast: (Any) -> T?)
    throws(ControlError) -> ClearableValue<T>?
  {
    assert(types[key] == .clearable(type), "\(prefix)\(key) is not a clearable \(type) here")
    guard let raw = values[key] else { return nil }
    if raw is NSNull { return .clear }
    guard let value = cast(raw) else { throw invalid(key) }
    return .set(value)
  }

  private static func isBool(_ raw: Any) -> Bool {
    (raw as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
  }

  private static func asInt(_ raw: Any) -> Int? { isBool(raw) ? nil : raw as? Int }

  private static func asBool(_ raw: Any) -> Bool? { isBool(raw) ? raw as? Bool : nil }

  private static func asUUID(_ raw: Any) -> UUID? {
    (raw as? String).flatMap(UUID.init(uuidString:))
  }
}
