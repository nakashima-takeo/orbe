---
title: ビルド手順
description: Orbe.app と iPhone アプリの生成・起動まで。前提ツール・ghostty の pin と改造・チャネル・lint / format
updated: 2026-12-31
---

# ビルド手順

libghostty は、ghostty の fork [`nakashima-takeo/ghostty`](https://github.com/nakashima-takeo/ghostty) が固定 SHA で焼いた配布物（Release の `GhosttyKit.zip` と `GhosttyVt.zip`）を、SwiftPM が取得して使う。Orbe のビルドは ghostty を焼かない。

## 前提ツール

| ツール | 要否 | 入手 |
|---|---|---|
| **フル Xcode（26 系以上）** | **必須** | App Store か Apple Developer から。Swift ツールチェーンと Icon Composer 形式のアイコンを扱う `actool` を使う。CLT だけでは不可。 |
| [mise](https://mise.jdx.dev/) | lint に必須 | `brew install mise`。[`mise.toml`](../../mise.toml) が固定する SwiftLint の版と、CI の Linux で使う Swift の版を管理するツール。導入は `mise install`（macOS では SwiftLint だけが入る）。 |

Xcode を導入して初回セットアップを済ませたら、使用中の開発ツールを確認する。

```bash
xcode-select -p
xcodebuild -version
```

`xcode-select -p` が `/Library/Developer/CommandLineTools` を指している場合は、使う Xcode へ切り替える。標準の配置なら次のコマンドを使う。

```bash
sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
```

アイコンは [`app/Orbe.icon`](../../app/Orbe.icon/) の [Icon Composer 形式](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)を使い、[`build-app.sh`](../../scripts/build-app.sh) が `actool` でコンパイルする。CLT には `actool` が無い（実測）ので、フル Xcode は回避不能。

## バージョン pin

- ghostty: [`Package.swift`](../../Package.swift) の `ghosttyRelease` にあるタグ `ghosttykit-<SHA>` が pin。GhosttyKit と GhosttyVt の url は、どちらもここから作る。SHA を直書きするのはここだけ。タグはその SHA のコミットを指す。API の正はその SHA の `include/ghostty.h` と `include/ghostty/vt/`（xcframework の `Headers/` にも入っている。外部契約は [spec/terminal/libghostty.md](../spec/terminal/libghostty.md)）。
- libghostty は alpha・API 非安定のため、**main 追従ではなく固定 SHA で pin**。アップグレード時はヘッダの型差分を確認。
- 配布物は、1 回のビルドから作る 2 つの zip（ReleaseFast・arm64）。どちらも配布物自身の帰属表記（`NOTICE`・`licenses/`）を持つ。焼き方は fork の `orbe/build.sh` が持つ。
  - `GhosttyKit.zip`: `GhosttyKit.xcframework`、`share/{ghostty,terminfo}`、`fonts/`（JetBrains Mono Nerd Font 4 本）。`Orbe` 本体がリンクし、`.app` に同梱する。
  - `GhosttyVt.zip`: `GhosttyVt.xcframework`。`OrbeTerminalHost` と `OrbeTests` がリンクする。
- 改造は、元にした上流の版ごとのブランチ（上流 1.4.0 なら `external-pty/1.4.0`）に、機能ごとのコミットで積む。fork の `main` には改造を入れない。`main` が上流と違うのは、配布物を作る仕組み（`orbe/` と workflow）だけ。
- `Package.swift` は、配布物の checksum（手元の zip なら path）を、全ターゲットのコンパイル引数に入れる——直接 import しないターゲットも配布物のモジュールを読むので、1 つでも抜けると、pin を変えた後に前の配布物のヘッダーで動き、メモリを壊すことがあるため。
- pin を進める:
  1. 改造のブランチを fork に push する。pin にする SHA は、いつもこのブランチのコミットのもの。上流の新しい版へ上げるときは、先に上流に追従し（fork の `orbe/README.md`）、改造のコミット列をその版へリベースしたブランチを push する。
  2. 所有者のトークン（手元の `gh` の認証）で tag を打つ。workflow の GITHUB_TOKEN は、workflow ファイルが既定ブランチと違うコミットに tag を作れないため。
     ```bash
     gh api repos/nakashima-takeo/ghostty/git/refs -f ref=refs/tags/ghosttykit-<40 桁 SHA> -f sha=<40 桁 SHA>
     ```
  3. fork の workflow を `main` から起動する（`gh workflow run orbe-ghosttykit.yml --repo nakashima-takeo/ghostty --ref main -f ghostty_sha=<40 桁 SHA>`）。zig の版は焼くソースの `build.zig.zon`（`minimum_zig_version`）から決まる。workflow は zip を自己検証してから、その tag に Release `ghosttykit-<SHA>` を出し、`GhosttyKit.zip`・`GhosttyVt.zip` と、それぞれの `.sha256` を置く。Release を出す前に失敗したら、同じ tag のまま起動し直せばよい。
  4. `Package.swift` の `ghosttyRelease` を新しい tag に、2 つの checksum をそれぞれの `.sha256` の中身に書き換える。
- 依存の顔ぶれが変わったときは [licensing](../spec/platform/licensing.md) に従う。
- 公開した Release は差し替えない（checksum を全員が固定しているため。fork は Immutable releases にしてある）。焼き直しが要るときは ghostty の SHA を変える。
- tree-sitter 本体は `exact: "0.26.11"`（C API を `OrbeEditorCore` から直接呼ぶ）。0.26.12・0.26.13 はエラー回復が退行していて、Orbe のソースを連結した 1.2MB の Swift が文書全体で ERROR 1 つに崩れ、色がほぼ消える。退行は 2 つある——0.26.12 の 3ee7c639（master の 15ea3328）は UTF-16 の入力で、0.26.13 の f837fc98（master の 869638f6、上流 Issue #5910）は UTF-8 でも崩す。どちらも 0.27.0 にある。0.26.12〜13 で入った query の修正は、同梱の queries の結果を変えない（直ったのは量化子のすぐ隣に置いた anchor と `(MISSING)` の扱いで、どちらも使っていない）。
- tree-sitter を上げるときに確かめること: 実在の大きなファイル（Orbe の `Sources` を連結した Swift など）を UTF-16 で解析して（Orbe の入力。tree-sitter の CLI は UTF-8 で解くので、UTF-16 だけの崩れを見逃す）全体 ERROR に崩れない／同梱の queries（highlights は連結、injections は単独）がすべて組める／誤りの無い見本（16 文法）の構文木と capture の列が前の版と一致する。
- tree-sitter 0.27 以降は上流の `Package.swift` が無い。上げるときは `lib` の C ソースを取り込む自前の target に移る（sources は `lib/src/lib.c` の 1 本、公開ヘッダは `lib/include`——上流の CMake と同じ組み方。0.27.0 の `lib/src` には wasm 用の C（`src/wasm-stdlib`）があり、`lib/src` を丸ごと sources にするとそれまで拾ってネイティブでは組めない）。
- 文法のうち javascript 0.23.1 / css 0.23.2 / python 0.23.6 / yaml 0.7.0 は `exact`。これより新しいタグ（javascript / css / python の v0.25.0、yaml の v0.7.1 以降）の `Package.swift` は `sources` を `FileManager.default.fileExists(atPath: "src/scanner.c")` で条件分岐しており、依存として評価されると cwd 相対の判定が false になって scanner.c がリンクされない（ファイル自体は存在する）。上げるときは当該タグの `Package.swift` の `sources` が `fileExists` で分岐していないか確認する——分岐していれば scanner.c を持つ文法は必ずリンクに失敗する。`from:` の文法も上流が同じ manifest へ移れば同じ失敗をする。
- swift 0.7.3-with-generated-files も `exact`。生成済みの `src/parser.c` を持つのは `-with-generated-files` の付いたタグだけで（素のタグ `0.7.3` の `src/` には無い）、SemVer ではこれはプレリリースなので素のタグより古い版になる。`from:` にすると parser.c の無いタグに解決されてビルドが落ちる。上げるときも `-with-generated-files` の付いたタグを `exact` で指す。

## ビルド手順（Xcode 導入後）

```bash
git clone https://github.com/nakashima-takeo/orbe.git
cd orbe
./scripts/build-app.sh
open build/Orbe.app
```

`build-app.sh` は、既定で debug ビルドの `.app` を作る。`-c debug|release` は `swift build` と同じ指定で、出力先はどちらも `build/Orbe.app`。

- **debug（既定）**は、動作確認に使う。`swift build --build-tests` と成果物を共有するので、その後に実行すると、本体を再コンパイルせずに終わる。
- **release** は、最適化したビルド。常用の開発版（`scripts/install.sh`）と公開リリース（`scripts/release-app.sh`）が使う。計測や、滑らかさの確認など、速さを見るときは `./scripts/build-app.sh -c release` で作る。

`git worktree add` で切った作業場でも、何も準備せずに同じコマンドで動く。ghostty の配布物（合わせて約 42MB）は初回の `swift build` で取得され、ユーザー単位のキャッシュ（`~/Library/Caches/org.swift.swiftpm`）に残るので、2 つ目以降の作業場では再ダウンロードしない。展開先は作業場ごとの `.build`。

`build/Orbe.app` と `/Applications/Orbe Dev.app` は同じ bundle id なので、state も control.sock も共有する。1 つの state ディレクトリを使える Orbe は同時に 1 つなので（[persistence](../spec/platform/persistence.md#state-ディレクトリの専有)）、常用の Orbe Dev を起動したまま新ビルドを起動すると、`open` でも実行ファイルの直接起動（`.build/debug/Orbe` を含む）でも、常用の Orbe Dev が前面に出るだけで、新ビルドのウィンドウは開かない（症状は「新ビルドにしたのに直っていない」という遠い形で出る）。常用を入れ替えるなら[開発版の入れ替え](#開発版の入れ替え)を使い、本物に触らず確かめるなら `ORBE_STATE_DIR` で隔離する（`scripts/sandbox-run.sh start`。手順は `.claude/skills/sandbox-run`）。

`build-app.sh` は `swift build` の後、SwiftPM が `GhosttyKit.zip` を展開した先（`.build/artifacts/<作業場のディレクトリ名の小文字>/GhosttyKit/`）から share とフォントを Orbe.app に同梱する。見つからなければ止まる。

`Orbe.app/Contents/Helpers/OrbeTerminalHost.app` は、[端末ホスト](../spec/terminal/host-process.md)のアプリ。`build-app.sh` が、実行ターゲット `orbe-terminal-host` と `app/terminal-host/` の Info.plist・日英の `InfoPlist.strings` から組み立て、`Orbe.app` と一緒に署名する。隣の `orbe-terminal-host-launcher` は、Orbe が端末ホストを起動するときに実行する。公開用の署名をする `release-app.sh` は、どちらかが入っていないか、署名に誤りがあれば止まる。

### 開発版の入れ替え

`scripts/install.sh` は、release ビルドの `.app` を作り、隔離して起動を確かめてから、`scripts/swap-app.py` で `/Applications/Orbe Dev.app` を入れ替えて開き直す。Orbe Dev だけが終わり、タブのシェルは動き続ける（[更新のための終了](../spec/platform/update.md#更新のための終了)）。

- 起動の確認は、`scripts/sandbox-run.sh start --unattended` で行い、ウィンドウは出ない。ビルド・起動の確認・確認の後片付けのどれかに失敗すると、常用の開発版を変えずに失敗で終わる。
- 未保存の文書や、動いているハーネス・ジョブがあると、Orbe Dev に確認の画面が出る。答えるまで、時間の上限なく待つ。取り消すと、何も変えずに失敗で終わる。
- 入れ替えは実行元から切り離して行うので、Orbe Dev のタブ・ハーネス・ジョブのどこから実行しても最後まで進む。⌃C で止まるのは、経過の表示だけ。
- 経過は、Orbe Dev の state ディレクトリの `swap.log` にも残る。

### ビルドチャネル（ORBE_CHANNEL）

`ORBE_CHANNEL`（既定 `dev`）がチャネルの唯一の入力。`build-app.sh` がここから identity・Swift 定義・
アイコンをすべて導出する。`release-app.sh`（公開リリース）だけが `export ORBE_CHANNEL=release` して呼ぶ。
最適化するかどうかは、チャネルと関係なく `-c` で決まる。常用の開発版は、dev チャネルの release ビルド。

| | dev（既定） | release |
|---|---|---|
| CFBundleIdentifier | `dev.orbe.app.dev` | `dev.orbe.app` |
| CFBundleName / DisplayName | Orbe Dev | Orbe |
| Swift 定義 | なし | `-Xswiftc -DORBE_RELEASE` |
| アイコン背景 | アンバー | 白/紫 |
| `install.sh` の入れ替え先 | `/Applications/Orbe Dev.app` | （公開 DMG から手で置く） |

- dev と release は**別 identity のアプリとして共存する**。state dir・control.sock・UserDefaults は
  bundle id 由来なので自動で分かれる（[persistence](../spec/platform/persistence.md)）。成果物パスは両者とも `build/Orbe.app`。
- release をオプトインにしてあるのは、素の `swift build`（`scripts/orbe-mcp.sh` 等）がフラグ差分で
  焼き直しても dev のままになるようにするため。逆にすると、そこで本番 identity へ静かに落ちる。

> 静的ライブラリのため Package.swift で Metal/CoreText/AppKit 等のシステムフレームワークを明示リンクしている。

### リソース解決

ghostty は shell-integration / themes / terminfo を**実行体からの相対**で自動検出する（`Contents/Resources/terminfo/78/xterm-ghostty` をセンチネルに climb）。`build-app.sh` がこれらを `Orbe.app/Contents/Resources/{ghostty,terminfo}` に同梱するため、`.app` は **環境変数なしで自己完結**する（ghostty 公式アプリと同じ方式）。

エディターの色付け規則（tree-sitter の queries）は SwiftPM が文法ごとに `TreeSitter<Pkg>_TreeSitter<Target>.bundle` へ写す。`build-app.sh` がそれを `Contents/Resources/` 直下へ並べ（16 個揃わなければ落ちる）、`swift build` ではビルド成果物の隣（`.build/<config>/`）にあるので、どちらでも `LanguageRegistry` が実行体の隣から解く。テストは同梱物を持たない実行体なので `.build/debug` を明示注入する。

`swift build` で作った実行ファイル（`.build/debug/Orbe`）を直接起動しても、端末は開けない。シェルを動かす[端末ホスト](../spec/terminal/host-process.md)のアプリが、`Orbe.app` の中にしか無いため。動作を確かめるときは、`build-app.sh` で `.app` を作り、`scripts/sandbox-run.sh start` で起動する（手順は `.claude/skills/sandbox-run`）。

## ghostty を改造して試す

前提: Metal Toolchain（`xcodebuild -downloadComponent MetalToolchain`）と、焼くソースの `build.zig.zon` の `minimum_zig_version` に合う Zig（ghostty の build は major.minor の一致と、patch が最小値以上であることを要求する）。

1. fork を `git clone --no-tags https://github.com/nakashima-takeo/ghostty.git` で取り、pin の SHA からブランチを切って改造する。タグを取らないのは、ghostty の build が HEAD に付いたタグをリリースの版とみなし、焼いたコミットに付く fork の Release タグで止まるため。
2. fork の `main` の `orbe/build.sh <改造したソース> <出力フォルダー>` で、フォルダーに `GhosttyKit.zip` と `GhosttyVt.zip` を作る。ソースが `orbe/` を含まないときは、`main` の checkout（または `git worktree`）から build.sh を実行する。公開前と同じ検証は `orbe/verify/check.sh <GhosttyKit.zip> <GhosttyVt.zip> <焼いたコミットの 40 桁 SHA>` で行う。
3. Orbe の `Package.swift` の GhosttyKit と GhosttyVt を、一時的に `binaryTarget(name:path:)` で 2 つの zip（相対パス）に差し替え、`swift build` か `build-app.sh` を実行する。zip を作り直せば次のビルドで再展開される。前に作った zip と切り替えて試すときは、上書きせずに別の path に置く（同じ path の zip を古いものに替えると、替える前のヘッダーが使われることがある）。差し替えはコミットしない。

改造を pin にするときは、ブランチを fork に push し、その SHA で「pin を進める」の 2 から従う。

## iPhone アプリ

`ios/OrbeMobile.xcodeproj` を、iOS 27 の SDK を含む Xcode 27 でビルドする。署名の設定が無くても、シミュレーターで動く。操作は `scripts/ios-app.sh` にまとめてある。

```bash
scripts/ios-app.sh run                            # ビルドして、ホームから開く
scripts/ios-app.sh run plan                       # 画面の名前を指定すると、その画面から始まる
scripts/ios-app.sh build                          # アプリと自動テストのビルドだけ。シミュレーターは起動しない
scripts/ios-app.sh test                           # 自動テスト（画面を操作するテストを含む）
scripts/ios-app.sh shots build/ios/shots          # 見本の画面をすべて撮る
scripts/ios-app.sh shots build/ios/shots gw plan  # 指定した画面だけを撮る
```

- 知らない画面の名前を渡すと、使える名前を示して止まる。
- ビルドの出力は `build/ios/`。
- シミュレーターの端末は、作業場ごとに専用のもの（`Orbe <作業場のフォルダー名>`、iPhone 17）を使い、無ければ作る。端末を共有すると、別の作業場のビルドが、確認中のアプリを上書きするため。端末は作業場を消しても残るので、作業場と一緒に、`xcrun simctl delete "Orbe <作業場のフォルダー名>"` で消す。
- `test` と `shots` は、終わると（失敗したときも）端末を終了する。端末の起動は負荷が高く、起動したままでも CPU とメモリを使うため。`run` は、人が操作するので起動したままにし、終了のコマンドを表示する。テストでも、端末の複製は作らない。
- 同じ作業場の中では、テストと確認が同じ端末を使う。アプリを確認している間は、`test` と `shots` を実行しない。
- Xcode でプロジェクトを開くと、署名のチームが `project.pbxproj` に書き込まれることがある。コミットの前に差分を確かめ、チーム ID を入れない。

### アプリの CI

[`ios.yml`](../../.github/workflows/ios.yml) が、`main` への push と、アプリに関わるファイル（`ios/`・`scripts/ios-app.sh`・`ios.yml`）を変えた PR で、`scripts/ios-app.sh` の `build`・`test`・`shots` を順に実行する。ほかの PR では、`ios-app` のジョブをスキップする。

撮った見本の画面は、実行ごとの artifact `ios-screenshots` に残る。手元でシミュレーターを起動しなくても、PR の画面を見られるようにするため。テストが失敗しても撮影は行い、ビルドが失敗したときは行わない。画面を撮れないときや、表示中にアプリが終了したときも、ジョブは失敗する。画像の見た目は判定しないので、人が見て確かめる。

```bash
gh run download <実行の ID> --name ios-screenshots --dir build/ios/shots
```

テストの結果は、artifact `ios-test-result` に残る。成功したときも、キーボードを出した画面の画像が入る。次のコマンドで取り出す。

```bash
gh run download <実行の ID> --name ios-test-result --dir build/ios/test.xcresult
xcrun xcresulttool export attachments --path build/ios/test.xcresult --output-path build/ios/attachments
```

ランナーは `xcode-27`。Xcode の版は、`ios.yml` の `DEVELOPER_DIR` で指定する。SDK と同じ版の iOS シミュレーターと iPhone 17 がランナーに入っている Xcode のうち、最も新しい版を選ぶ。その版がランナーから外れると、ジョブが失敗する。手元の Xcode のほうが新しいときも、CI の版に無い API は使わない。

## lint・format

- lint: `mise exec -- swiftlint lint --strict --quiet`（SwiftLint。バージョンは mise.toml で pin。導入は `mise install`）
- format チェック: `swift format lint --strict --recursive Sources Tests Plugins Tools ios Package.swift`／整形: `swift format --in-place --recursive Sources Tests Plugins Tools ios Package.swift`（toolchain 内蔵）
- コミット時の自動チェック: `brew install lefthook && lefthook install`（clone 後 1 回）
- CI（GitHub Actions）が push / PR で lint・format・build・test を実行する。lint・format は Linux（`ubuntu-24.04`）、build・test は macOS（`macos-26`）で動く。iPhone アプリの build・test と画面の撮影は[別のワークフロー](#アプリの-ci)で動く
- CI の `swift format` の版は、`mise.toml` の `swift` で決まる。build・test が使う Xcode に付属する Swift の版に揃え、その Xcode を上げるときに合わせて上げる。手元の Xcode に付属する版と CI の版で結果が違うときは、CI の結果に合わせる
