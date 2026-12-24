import Foundation

/// root でのキー操作の意味。stepper は ←→ で増減（fontSize）、toggle は ←/→/↵ で反転（cursor-style-blink）、
/// drillIn は ↵/→ でサブパレットへ潜る。値域・既定は `domain`/`defaultValue` が持つ（activation は操作種別のみ）。
enum RootActivation: Equatable { case stepper, toggle, drillIn }

/// 設定値の値域（検証と control の domain 提示・永続 codec の型決定の SSOT）。
enum SettingDomain {
  case intRange(ClosedRange<Int>, step: Int, unit: String)
  /// 離散した整数の閉じた選択肢（harness-fallback-threshold）。値域外の中間値は受けない。
  case intChoices([Int], unit: String)
  case toggle
  /// theme（固定3値）・fontFamily（FontCatalog）・defaultAgent（検出済み）等の列挙。
  case enumeration(values: () -> [String], dropsInvalidOnDecode: Bool = false)
  /// agentStateIcons（状態名→SF Symbol 名）・カスタム音源（file/name/duration）。
  /// allowedKeys は提示用（control の domain が名乗る。値域として縛らない）。
  case stringMap(allowedKeys: () -> [String])
  /// worktreeDir（作成先テンプレート）。値域は列挙でなく構文（`WorktreePathTemplate.validate`）で縛る。
  case pathTemplate
  /// エージェント起動コマンド（1 行のシェルコマンド文字列）。構文検証は `AgentLaunchCommand` に一本化する。
  case launchCommand(defaultCommand: String)

  /// control config_list の type 提示。
  var typeName: String {
    switch self {
    case .intRange, .intChoices: return "int"
    case .toggle: return "bool"
    case .enumeration: return "enum"
    case .stringMap: return "map"
    case .pathTemplate, .launchCommand: return "string"
    }
  }

  /// JSON 値を検証して `SettingValue` へ（型不一致・値域外は nil）。control config_set の唯一の検証点。
  func validate(_ jsonValue: Any) -> SettingValue? {
    switch self {
    case .intRange(let range, _, _):
      guard let v = Self.integer(jsonValue), range.contains(v) else { return nil }
      return .int(v)
    case .intChoices(let values, _):
      guard let v = Self.integer(jsonValue), values.contains(v) else { return nil }
      return .int(v)
    case .toggle:
      guard let v = jsonValue as? Bool else { return nil }
      return .bool(v)
    case .enumeration(let values, _):
      guard let s = jsonValue as? String else { return nil }
      // 空の値域は「静的に閉じていない開いた列挙」＝任意文字列を受ける（defaultAgent は検出済みが
      // 動的なため静的値域を持たず、未検出のコマンド名も設定として保存できる）。theme/fontFamily は
      // 非空の閉じた値域で membership 検証する。
      let allowed = values()
      guard allowed.isEmpty || allowed.contains(s) else { return nil }
      return .string(s)
    case .stringMap:
      // 文字列マップとしてだけ受け、key/値は縛らない（意味づけと parse は各値型が 1 箇所で持つ）。
      guard let m = jsonValue as? [String: String] else { return nil }
      return .stringMap(m)
    case .pathTemplate:
      // 構文検証（未知トークン・{slug} 欠落・相対解決）はテンプレートエンジンに一本化。
      // パレット・orb config・control の全経路がここを通る。
      guard let s = jsonValue as? String, WorktreePathTemplate.validate(s) == nil else {
        return nil
      }
      return .string(s)
    case .launchCommand:
      guard let s = jsonValue as? String,
        case .success(let normalized) = AgentLaunchCommand.validateForSave(s)
      else { return nil }
      return .string(normalized)
    }
  }

  /// JSON の真偽値は `Int` としても読めるので、除く。
  private static func integer(_ jsonValue: Any) -> Int? {
    let isBool = (jsonValue as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
    return isBool ? nil : jsonValue as? Int
  }

  /// 永続 decode: canonical key の JSON 値を domain の型で読む（`SettingsLayer` の codec が使う）。
  /// 値域の担保もここが持つ——ディスクは人が手で書ける入力なので、読んだ値がそのまま実効値に
  /// なると値域は「設定パレット経由でだけ守られる約束」に痩せる。`validate`（control config_set）は
  /// 呼び出し元に拒否を返せるが読出には返す先が無いため、最寄りの端へ丸めて受ける
  /// （既定へ落とすと「大きくしたい／小さくしたい」という書き手の意図まで捨ててしまう）。
  func decodeValue<K: CodingKey>(from c: KeyedDecodingContainer<K>, forKey key: K) throws
    -> SettingValue
  {
    switch self {
    case .intRange(let range, _, _):
      let v = try c.decode(Int.self, forKey: key)
      return .int(min(range.upperBound, max(range.lowerBound, v)))
    case .intChoices(let values, _):
      let v = try c.decode(Int.self, forKey: key)
      guard values.contains(v) else {
        throw DecodingError.dataCorruptedError(
          forKey: key, in: c, debugDescription: "invalid integer choice")
      }
      return .int(v)
    case .toggle: return .bool(try c.decode(Bool.self, forKey: key))
    case .enumeration(let values, let dropsInvalidOnDecode):
      let raw = try c.decode(String.self, forKey: key)
      if dropsInvalidOnDecode {
        let allowed = values()
        guard allowed.isEmpty || allowed.contains(raw) else {
          throw DecodingError.dataCorruptedError(
            forKey: key, in: c, debugDescription: "invalid enumeration value")
        }
      }
      return .string(raw)
    case .pathTemplate:
      let raw = try c.decode(String.self, forKey: key)
      guard WorktreePathTemplate.validate(raw) == nil else {
        throw DecodingError.dataCorruptedError(
          forKey: key, in: c, debugDescription: "invalid worktree path template")
      }
      return .string(raw)
    case .launchCommand:
      let raw = try c.decode(String.self, forKey: key)
      guard case .success(let normalized) = AgentLaunchCommand.normalizeAndCheckSyntax(raw) else {
        throw DecodingError.dataCorruptedError(
          forKey: key, in: c, debugDescription: "invalid agent launch command")
      }
      return .string(normalized)
    case .stringMap: return .stringMap(try c.decode([String: String].self, forKey: key))
    }
  }
}
