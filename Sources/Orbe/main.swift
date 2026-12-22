import AppKit

// 制御ソケットのクライアントは応答を受ける前に切断しうる（待ちの上限で諦めた orbe-report 等）。
// その後 Orbe 側が応答を write すると EPIPE → SIGPIPE で本体プロセスが落ちうる。
// IPC サーバを内包するプロセスの定石として SIGPIPE を無視し、write は戻り値で扱う。
signal(SIGPIPE, SIG_IGN)

// 親エージェントのセッション判定マーカーと、親の Orbe のタブから継いだ値（注入した印・シェル統合の機能一覧・
// PATH の GUI 本体のディレクトリ）を一掃する。
// CLAUDE_CODE_USE_BEDROCK / _USE_VERTEX 等のユーザー設定・認証系は子が必要とするため残す。
for key in OrbeRuntimeEnv.inheritedSessionMarkers + OrbeRuntimeEnv.markerNames {
  unsetenv(key)
}
unsetenv(OrbeRuntimeEnv.shellFeaturesName)
if let path = ProcessInfo.processInfo.environment["PATH"] {
  setenv("PATH", OrbeRuntimeEnv.removingGUIDirectories(from: path), 1)
}

// zsh 補完の ZDOTDIR shim を GUI プロセス env に据える。surface spawn の base env は
// プロセス env そのものなので、Ghostty 初期化（下の Ghostty.shared）より前に一度だけ行う。
CompletionShim.activate()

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
