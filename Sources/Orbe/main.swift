import AppKit

// 制御ソケットのクライアントは応答を受ける前に切断しうる（待ちの上限で諦めた orbe-report 等）。
// その後 Orbe 側が応答を write すると EPIPE → SIGPIPE で本体プロセスが落ちうる。
// IPC サーバを内包するプロセスの定石として SIGPIPE を無視し、write は戻り値で扱う。
signal(SIGPIPE, SIG_IGN)

// 親エージェントのセッション判定マーカーと、親の Orbe のタブから継いだ値（注入した印・シェル統合の機能一覧・
// PATH の GUI 本体のディレクトリ）と、親の Orbe のジョブから継いだ値を一掃する。
// CLAUDE_CODE_USE_BEDROCK / _USE_VERTEX 等のユーザー設定・認証系は子が必要とするため残す。
for key in OrbeRuntimeEnv.inheritedSessionMarkers + OrbeRuntimeEnv.markerNames
  + JobCommand.variableNames
{
  unsetenv(key)
}
setenv(OrbeRuntimeEnv.shellFeaturesName, "", 1)
if let path = ProcessInfo.processInfo.environment["PATH"] {
  setenv("PATH", OrbeRuntimeEnv.removingGUIDirectories(from: path), 1)
}

// state ディレクトリを専有する。state に触れる処理（下の ShellPATH が最初）より前に行う。
// 専有できない理由が「別のプロセスが専有中」でなければ、専有なしで起動を続ける——ロックが使えない環境で
// ターミナルが起動しない害の方が大きい。
let stateDirLock: StateDirLock?
switch StateDir.base().map(StateDirLock.acquire(in:)) {
case .acquired(let lock):
  stateDirLock = lock
case .held(let holder):
  // 相手を前面に出せるかは起動方法で変わる。通常のアプリとして NSApplication へ接続すると、実行ファイルの直接起動では
  // activate が拒否され、接続しないと、`open -n` では成功を返しても前面に出ないことがある。接続して UI を持たない
  // プロセスになれば、どちらでも通る。
  NSApplication.shared.setActivationPolicy(.prohibited)
  holder.flatMap(NSRunningApplication.init(processIdentifier:))?.activate()
  NSLog(
    "%@",
    "[state] state directory is in use by another Orbe (pid \(holder.map(String.init) ?? "unknown")), exiting"
  )
  exit(0)
case .unavailable(let reason):
  NSLog("%@", "[state] cannot lock the state directory, continuing without it: \(reason)")
  stateDirLock = nil
case nil:
  stateDirLock = nil
}

// zsh 補完の ZDOTDIR shim を GUI プロセス env に据える。surface spawn の base env は
// プロセス env そのものなので、Ghostty 初期化（下の Ghostty.shared）より前に一度だけ行う。
for (name, value) in CompletionShim.environmentChanges() {
  if let value { setenv(name, value, 1) } else { unsetenv(name) }
}

// 子プロセスへ渡す PATH の解決を背景で仕掛ける。ログインシェルは重い rc を持ちうるので、
// libghostty 初期化とウィンドウ復元の裏を頭出しに使い、誰かが PATH を要るまでに着地させる。
ShellPATH.shared.start()

// エントリポイント。AppKit ライフサイクルで起動する。
let app = NSApplication.shared
app.setActivationPolicy(.regular)
TerminalFonts.registerBundled()  // 同梱等幅チェーン用 TTF を .process 登録（フォント解決より前）
_ = Ghostty.shared  // libghostty 初期化（app/config/runtime callbacks）
let delegate = AppDelegate()
app.delegate = delegate
app.run()
