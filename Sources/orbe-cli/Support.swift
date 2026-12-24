import Foundation
import OrbeSessionLog

// orbe-cli の出力・終了・引数ヘルパ。main.swift（socket クライアント）・`Commands+<ドメイン>.swift`
// （サブコマンド）が共用する。
// 終了コードは 0 成功 / 2 usage エラー / 1 RPC・接続エラー / 124 待機の時間切れ /
// 3・4 は `agent prompt` の待ち・終了（Commands+Agent.swift）と、`job wait` の確認待ち・成功以外の終わり（Commands+JobHistory.swift）。

// MARK: - 出力・終了

/// トップの `--json` フラグ（read 出力は生 JSON、error は {"error":{code,message}}）。
var wantJSON = false

func printJSON(_ value: Any) {
  guard
    let data = try? JSONSerialization.data(
      withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
    let s = String(data: data, encoding: .utf8)
  else { return }
  print(s)
}

func stderrLine(_ message: String) {
  FileHandle.standardError.write(Data((message + "\n").utf8))
}

/// 端末から取り出した生テキストをそのまま stdout へ出す（`print` と違い改行を足さない）。
/// 取得した端末テキストは整形済みの報告ではなく捕捉した中身なので、`orb tab text > snapshot.txt`
/// が画面をそのまま再現できる必要がある。
func writeRaw(_ text: String) {
  FileHandle.standardOutput.write(Data(text.utf8))
}

/// タブ区切りの行に載せるセル（hook・OSC 7・人や agent が書いた任意文字列が載る）。タブは列を、改行類は
/// 行を壊し、ESC 等は読み手の端末が解釈し、向きを変える制御文字は後続の列の見た目を入れ替えるので、
/// これらは空白にする。それ以外の書式文字（ZWJ 絵文字の U+200D など）は表示を壊さないので残す。
func tsvCell(_ s: String) -> String {
  var scalars = String.UnicodeScalarView()
  for scalar in s.unicodeScalars {
    let breaks =
      scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar)
      || (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
    scalars.append(breaks ? " " : scalar)
  }
  return String(scalars)
}

/// usage エラー（引数不正）。終了コード 2。
func usageDie(_ message: String) -> Never {
  stderrLine("error: \(message)")
  exit(2)
}

/// 接続・文脈解決の失敗（終了コード 1）。`--json` では RPC エラーと同じ `{"error":{code,message}}`
/// を stdout へ載せる——書式が経路によって割れると、機械可読を謳いながら一部の失敗だけ
/// パースできない出力になる。
func transportDie(_ message: String) -> Never {
  if wantJSON {
    printJSON(["error": ["code": -1, "message": message]])
  } else {
    stderrLine(message)
  }
  exit(1)
}

/// JSON 値を人間可読な 1 語へ整形する（Bool は NSNumber と衝突するため CFBoolean で判定）。
func display(_ value: Any) -> String {
  if let n = value as? NSNumber {
    if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
    return n.stringValue
  }
  if value is NSNull { return "(unset)" }
  if let s = value as? String { return s }
  return String(describing: value)
}

/// 待機の時間切れ（`wait` / `agent prompt`）。終了コード 124 は GNU timeout(1) の時間切れと同じ値で、
/// 待っていたことが起きていないのに exit 0 を返さない（`orb wait … && 次の処理` が時間切れで先へ
/// 進む形を作らない）。`--json` は control の result を stdout へ、非 json は理由だけを stderr へ
/// （stdout へ出すと `text=$(orb wait …)` が偽のイベントを掴む）。
func timedOutDie(_ result: Any) -> Never {
  if wantJSON { printJSON(result) } else { stderrLine("timed out") }
  exit(124)
}

/// `<group>` 直下の操作へ振り分ける。操作が無ければ usage（exit 2）、`--help` は exit 0。
func commandGroup(
  _ args: [String], _ group: String, _ actions: [String: ([String]) -> Never], _ usage: String
) -> Never {
  guard let action = args.first else { usageExit(usage, 2) }
  if let run = actions[action] { run(Array(args.dropFirst())) }
  if hasHelp([action]) { usageExit(usage, 0) }
  usageDie("unknown \(group) command: \(action)")
}

func usageExit(_ usage: String, _ status: Int32) -> Never {
  print(usage)
  exit(status)
}

/// control を叩き、成功なら result を返す。
func callOrExit(_ method: String, _ params: [String: Any]) -> Any {
  valueOrExit(controlRequest(method: method, params: params))
}

/// 成功なら result を返す。RPC/接続エラーは出力して終了コード 1 で抜ける。
func valueOrExit<Value>(_ response: RPCResult<Value>) -> Value {
  switch response {
  case .ok(let result):
    return result
  case .rpcError(let code, let message):
    if wantJSON {
      printJSON(["error": ["code": code, "message": message]])
    } else {
      stderrLine("error \(code): \(message)")
    }
    exit(1)
  case .transport(let message):
    transportDie(message)
  }
}

/// config key の行を control の `config_list` から引く（未知 key は usage エラー）。
/// get / set / unset が同じ SSOT・同じ文言・同じ終了コードで弾くための唯一の口。
/// `params` は読む層の指定で、`get` だけが `--workspace` の解決結果を渡す（set / unset は存在確認
/// だけなので層に依らない）。
func configRowOrDie(_ key: String, _ params: [String: Any] = [:]) -> [String: Any] {
  let settings =
    (callOrExit("config_list", params) as? [String: Any])?["settings"] as? [[String: Any]] ?? []
  guard let row = settings.first(where: { $0["key"] as? String == key }) else {
    usageDie("unknown config key: \(key)")
  }
  return row
}

// MARK: - 引数ヘルパ

/// `true/false/on/off/1/0` を Bool へ。それ以外は nil。
func parseBool(_ s: String) -> Bool? {
  switch s.lowercased() {
  case "true", "on", "1": return true
  case "false", "off", "0": return false
  default: return nil
  }
}

func hasHelp(_ args: [String]) -> Bool { args.contains("--help") || args.contains("-h") }

/// 値必須オプション（`--dir <path>` / `--cmd "…"`）を抜き取る（残りを inout で縮める）。
/// フラグ自体が無ければ nil。値が無い・`-` 始まり・空（空白だけを含む）なら usage エラー
/// （`label` が期待する値の形）。
///
/// **値の席は空けられない。**`orb tab new --dir "$DIR" --cmd "$CMD"` の `$DIR` が空になる形が両方入る:
/// 引用符が無ければトークンごと消えて次のフラグが値に化け（`--dir --cmd claude` は cwd が `--cmd` で
/// `claude` が捨てられる）、引用符があれば空文字が今いる場所に解決される。どちらも飲まれた側は
/// 残余に落ちないので `rejectLeftovers` では捕まらず、終了コードにも stdout にも stderr にも
/// 現れないまま、指定と違う cwd のタブ・指定と違う root の workspace ができる。
func takeOption(_ args: inout [String], _ name: String, requires label: String) -> String? {
  guard let i = args.firstIndex(of: name) else { return nil }
  guard i + 1 < args.count, !args[i + 1].hasPrefix("-"),
    !args[i + 1].trimmingCharacters(in: .whitespaces).isEmpty
  else {
    usageDie("\(name) requires \(label)")
  }
  let value = args[i + 1]
  args.removeSubrange(i...(i + 1))
  return value
}

/// 同じ値必須フラグの複数指定を全部抜き取る（`orb wait --kind agent_state --kind tab_closed`）。
/// 値の席の規則は `takeOption` と同一（複製しない）。1 個目しか見ない `takeOption` を素で使うと
/// 2 個目が残余に落ちて `rejectLeftovers` の usage エラーになる。
func takeOptions(_ args: inout [String], _ name: String, requires label: String) -> [String] {
  var out: [String] = []
  while let value = takeOption(&args, name, requires: label) { out.append(value) }
  return out
}

/// 値必須の整数オプション。既定は正整数（`--timeout-ms <ms>`）で、`atLeast: 0` にすると 0 を通す
/// （`--after <seq>`）。下限未満・非数値は usage エラー。`-` 始まりは `takeOption` が先に落とす。
func takeIntOption(
  _ args: inout [String], _ name: String, requires label: String, atLeast minimum: Int = 1
) -> Int? {
  guard let raw = takeOption(&args, name, requires: label) else { return nil }
  guard let n = Int(raw), n >= minimum else { usageDie("\(name) requires \(label)") }
  return n
}

/// 利用者が打ったパスを絶対パスへ直す。相対パスの基準（呼び出し元の cwd）を知っているのは `orb` だけで、制御 API は
/// 絶対パスしか受けない。直せないとき（存在しないユーザーを指す `~nouser`・cwd が消えている場合）はそのまま返し、制御 API の拒否に任せる。
func absolutePath(_ path: String) -> String {
  let expanded = (path as NSString).expandingTildeInPath
  guard !(expanded as NSString).isAbsolutePath else { return expanded }
  return URL(fileURLWithPath: expanded).standardizedFileURL.path
}

/// `--dir <path>` を抜き取り、絶対パスへ直して返す。
func takeDirectory(_ args: inout [String]) -> String? {
  takeOption(&args, "--dir", requires: "a <path> value").map(absolutePath)
}

/// `--text` / `--stdin` はちょうど一方が必須（`tab send` / `agent prompt` が同じ規則で受ける）。
func requireTextSource(text: String?, useStdin: Bool, verb: String) {
  if text != nil && useStdin { usageDie("pass only one of --text / --stdin") }
  guard text != nil || useStdin else { usageDie("\(verb) requires --text or --stdin") }
}

/// `--stdin` の中身を読む。0 バイトだけを弾き空白は通す——`printf '%s' "$PROMPT" | … --stdin` の
/// 未設定は 0 バイトとして現れる一方、ファイルや heredoc の正当な中身が空白・改行だけであることは
/// あり得るから（`--text` は空白のみも弾く非対称は意図的）。
func readStdinText() -> String {
  let data = FileHandle.standardInput.readDataToEndOfFile()
  guard !data.isEmpty else { usageDie("--stdin got no input") }
  guard let decoded = String(data: data, encoding: .utf8) else {
    usageDie("--stdin is not valid UTF-8")
  }
  return decoded
}

/// 値を取らないフラグ（`--scrollback` / `--stdin`）の有無を抜き取る。
func takeFlag(_ args: inout [String], _ name: String) -> Bool {
  guard let i = args.firstIndex(of: name) else { return false }
  args.remove(at: i)
  return true
}

/// config の `--workspace [<id|current>]`（optional-value）の解決結果。書き込み先が 3 つ実在するので
/// 3 態を持つ。値を省けるのは config 系だけで、他ドメインは `<id|current>` を必須とする——この
/// 非対称は spec の表記（`docs/spec/control/cli.md`）に揃えたもの。
enum WorkspaceTarget {
  case none  // --workspace 未指定
  case active  // --workspace のみ（値なし）
  case id(String)  // --workspace <id>（<id> は workspace の ID か current）
}

/// config の `--workspace [<id>]` を抜き取る。直後トークンが `-` 始まりでなく workspace の ID か `current` に
/// 解決できるなら値として消費して `.id`、無ければ `.active`、フラグ自体が無ければ `.none`。
///
/// `positionals` はそのサブコマンドが取る位置引数の数。bare と判定した後に残余がこれを超えるなら、
/// フラグ直後のトークンは値の意図だったので usage エラーにする。この判定が無いと順序で挙動が割れ、
/// 後置（`config set <key> <value> --workspace nosuch`）では解決できない指定が黙って捨てられ、
/// **指定したのと違う（アクティブな）workspace が書き換わる**。
func takeWorkspaceTarget(_ args: inout [String], positionals: Int) -> WorkspaceTarget {
  guard let i = args.firstIndex(of: "--workspace") else { return .none }
  let candidate = (i + 1 < args.count && !args[i + 1].hasPrefix("-")) ? args[i + 1] : nil
  if let candidate, let id = workspaceIdIfResolvable(candidate) {
    args.removeSubrange(i...(i + 1))
    return .id(id)
  }
  args.remove(at: i)
  if let candidate, args.count > positionals { usageDie("invalid workspace id: \(candidate)") }
  return .active
}

/// `tab list` / `tab new` / `agent list` / `agent spawn` / `agent resume` の `--workspace <id>`
/// （値必須）を抜き取る。フラグ自体が無ければ nil。この 5 つが `--workspace` を取る唯一の tab / agent
/// コマンドで、他は残余として usage エラーになる。bare（値なし）も解決できない値も usage
/// エラー——bare を黙ってアクティブ扱いにすると、絞り込みも開く先も指定と無関係に決まる。
///
/// 値の席の規則（`-` 始まり・空を取らない）は `takeOption` が唯一持つ（ここで二重実装しない）。
func takeWorkspaceId(_ args: inout [String]) -> String? {
  takeWorkspaceToken(&args).map(resolveWorkspaceId)
}

/// `--workspace <id|current>` の生トークン。UUID か `current` でなければ usage エラー。`current` の解決は制御 API を呼ぶので、
/// 残りの引数を調べ終えてから行う。
func takeWorkspaceToken(_ args: inout [String]) -> String? {
  guard let token = takeOption(&args, "--workspace", requires: "an <id>") else { return nil }
  guard UUID(uuidString: token) != nil || token == "current" else {
    usageDie("invalid workspace id: \(token)")
  }
  return token
}

/// フラグを取り切った後の残余を検査する。**全サブコマンドがこの関数を通る。**
///
/// `positionals` はそのサブコマンドが持つ位置引数の席の数。これを超えて残ったトークンは
/// どの席にも座れなかった＝解釈されなかったので usage エラー。`dashOK` は先頭から何席まで
/// `-` 始まりを値として通すかで、該当するのは `config set <key> <value>` の `<value>` だけ
/// （`config set font-size -1`。`<key>` の席は呼び出し側が別途弾く）。ws / tab は id も
/// 名前もパスも `-` 始まりを取らないので `dashOK: 0`＝先頭から検査する。
///
/// 残余に落ちる形は 2 通りある。フラグの抜き取り（`takeWorkspaceTarget` / `takeWorkspaceId` /
/// `takeOption`）は綴りが**完全一致**した 1 個目しか見ないので `--workspace=3`・`--dir=/x`
/// （= 区切り）・綴り誤り・2 個目の指定が落ち、フラグ名を書き忘れた値（`orb tab new /repo`）や
/// 席から溢れた位置引数（`orb tab close 5 6`）も落ちる。検査しないとどちらも黙って捨てられ、
/// exit 0 のまま**指定と違う対象**を触る——`tab new` はアクティブ WS の既定 cwd にタブが生え、
/// `ws new` は既定 root の workspace ができ、`tab list` は絞り込みが効かず全 WS のタブが出る。
/// `tab close` では指定と無関係な現タブが消える。いずれも終了コードにも stdout にも stderr にも
/// 現れない。
func rejectLeftovers(_ args: [String], positionals: Int, dashOK: Int = 0) {
  if let flag = args.dropFirst(dashOK).first(where: { $0.hasPrefix("-") }) {
    usageDie("unknown option: \(flag)")
  }
  if args.count > positionals {
    usageDie("unexpected argument: \(args[positionals])")
  }
}

/// `--since` の値を時刻に解く。`<n>m|h|d`（30m / 2h / 3d）は `now` からの相対、それ以外は ISO 8601。
/// どちらでもなければ usage エラー。秒・週・複合（`1h30m`）は受けない。
func parseSinceOrDie(_ raw: String, now: Date = Date()) -> Date {
  if let unit = raw.last, let n = Int(raw.dropLast()), n > 0 {
    switch unit {
    case "m": return now.addingTimeInterval(-Double(n) * 60)
    case "h": return now.addingTimeInterval(-Double(n) * 3600)
    case "d": return now.addingTimeInterval(-Double(n) * 86400)
    default: break
    }
  }
  guard let parsed = SessionEvent.parseISO8601(raw) else {
    usageDie("--since requires an ISO 8601 time (e.g. 2026-09-06T10:32:37Z) or <n>m|h|d")
  }
  return parsed
}

/// ISO 8601（`2026-09-06T10:32:37Z` / 小数秒付き）として解ける値を wire 形（ミリ秒・Z）に正規化して返す。
/// 解けなければ usage エラー。群の `at` との照合も、control へ渡す値も、この 1 形に揃う。
func parseISOOrDie(_ raw: String, flag: String) -> String {
  guard let parsed = SessionEvent.parseISO8601(raw) else {
    usageDie("\(flag) requires an ISO 8601 time (e.g. 2026-09-06T10:32:37Z)")
  }
  return SessionEvent.iso8601(parsed)
}

/// `<token>` が workspace の ID（UUID。大文字小文字を問わない）か `current` なら、解決した ID を返す（それ以外 nil＝値として
/// 消費しない）。ID は `list_workspaces` と同じ形（大文字）にそろえる——人向けの出力に出す ID が、一覧の id と同じ形になるため。
func workspaceIdIfResolvable(_ token: String) -> String? {
  if let id = UUID(uuidString: token) { return id.uuidString }
  if token == "current" { return activeWorkspaceId() }
  return nil
}

/// タブ系コマンドの現タブ既定。GUI が注入する `ORBE_TAB`（自タブ id）を読む。
func resolveCurrentTab() -> Int? {
  ProcessInfo.processInfo.environment["ORBE_TAB"].flatMap(Int.init)
}

/// tab 位置引数（省略時 ORBE_TAB）を解決する。位置引数があれば数値化（不正は usage エラー）、
/// 無ければ現タブ。どちらも無ければ nil（呼び出し側が `orb tab list` を促す誘導エラーへ）。
///
/// 位置引数が居るなら数値化に失敗した時点で usage エラー——`-h` のような非数値が黙って現タブ
/// 既定へ逸れることは無い。ただし `-1` は `Int()` を通るので、`-` 始まりを弾くのは呼び出し側の
/// `rejectLeftovers(_:positionals:dashOK:)` の役割。
func resolveTabArg(_ args: [String]) -> Int? {
  if let first = args.first {
    guard let id = Int(first) else { usageDie("invalid tab id: \(first)") }
    return id
  }
  return resolveCurrentTab()
}

/// Orbe 外で対象タブ省略時の誘導エラー（exit 2）。
func tabContextDie() -> Never {
  usageDie("no tab in context — pass a tab id (see: orb tab list)")
}

/// 前面 workspace の id（list_workspaces の active:true 要素）。無ければ transport エラー。
func activeWorkspaceId() -> String {
  let result = callOrExit("list_workspaces", [:])
  guard
    let list = (result as? [String: Any])?["workspaces"] as? [[String: Any]],
    let active = list.first(where: { $0["active"] as? Bool == true }),
    let id = active["id"] as? String
  else {
    transportDie("no active workspace")
  }
  return id
}

/// `<id|current>` を workspace の ID へ解決する。`current` は前面 workspace の ID。
func resolveWorkspaceId(_ arg: String) -> String {
  guard let id = workspaceIdIfResolvable(arg) else { usageDie("invalid workspace id: \(arg)") }
  return id
}
