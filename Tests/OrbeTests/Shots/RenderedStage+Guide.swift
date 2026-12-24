extension RenderedStage {
  /// 整形表示の見本の本文。
  static let guide = ##"""
    ---
    title: 整形表示の見本
    ---

    # 整形表示の見本

    Markdown の文書は、開くと**整形表示**になる。書かれた字のまま見たいときは、上のバーの右端のボタンで `コード表示` に替える。
    リンクは [Orbe のリポジトリ](https://github.com/nakashima-takeo/orbe) のように外部へも、[リストとタスク](#リストとタスク) のように
    文書の中へも張れる。~~取り消した字~~ と *強調* も出る。

    ## 読みやすさ

    段落は、字の大きさの 1.7 倍の行の高さで組み、幅が広い面では中央に置く。1 行が長くなりすぎないので、行の頭へ戻る目の動きが
    短い。見出しの前は広く、後ろは狭く空け、見出しが続く本文の側に付いて見えるようにする。

    > 引用は左の線で示す。整形表示の引用の中にも、`コード` や **太字** を置ける。
    >
    > 段落を分けても、1 つの引用として続く。

    ```swift
    /// 読んでいた所を、見せ方の間で受け渡す。
    func placeHeldPosition() {
      guard let held, !held.lent else { return }
      document.surface.scroll(to: place.position)  // 上端に置く
      let count = 42, name = "guide.md"
    }
    ```

    ### リストとタスク

    - 開いているファイルの列
      - 今の文書は列の先頭
      - 仮の文書は高々 1 つ
        - 未保存になると普通の文書になる
    - 差分の並び

    1. ツリーでファイルを選ぶ
    2. 整形表示で読む
       1. 見出しへ移る
       2. 検索する
    3. コード表示で直す

    - [x] 表を出す
    - [ ] 図を出す `[x]`
    - [x] 画像を出す

    | 入口 | 見せ方 | 件数 |
    |:--|:-:|--:|
    | ツリー | 今の見せ方 | 12 |
    | 検索結果 | コード表示 | 1,284 |
    | 復元 | **整形表示** | 3 |

    <details>
    <summary>折りたたみ</summary>

    開くと中の本文が見える。

    </details>

    ### 横に長い表とコード

    | 名前 | 役割 | 書く側 | 読む側 | 寿命 | 保存 | 補足 |
    |---|---|---|---|---|---|---|
    | EditorSession.documents | 開いている文書の列 | EditorSession だけが書く | EditorPaneView と TabGroup \##
    | 連が在る間 | 復元のために順とパスを保存する | 先頭が今の文書 |
    | DocumentStack.place | 読んでいた所 | 整形表示と差分 | コード表示と整形表示と差分 | 文書が開いている間 | 保存しない | 本文が変わると同じ行へ追従する |

    ```json
    {"identifier": "orbe-rendered", "trigger": {"url-filter": "^https://", "resource-type": ["image"]}, \##
    "action": {"type": "ignore-previous-rules"}, "comment": "https の画像だけを通す"}
    ```

    ### 画像

    ![層の図](layers.png)

    ![読めない画像の代替テキスト](missing.png)

    <p align="center"><img src="layers.png" width="240" alt="中央に置いた図"></p>

    ---

    Enter は <kbd>↵</kbd>、保存は <kbd>⌘S</kbd>。H<sub>2</sub>O と x<sup>2</sup> も出る。

    脚注は書かれた字のまま出る[^1]。

    [^1]: 脚注の本文。
    """##

  /// 読み込んでいない外部の画像の枠の見本の本文。
  static let remote = """
    # 外部の画像

    ![構成図](https://127.0.0.1:9/diagram.png)

    段落の途中に ![状態の図](https://127.0.0.1:9/state.png) が在っても、前後の字と同じ行に並ぶ。代替テキストの無い画像は
    ![](https://127.0.0.1:9/images/architecture-overview.png) のようにファイル名を出す。

    [![ビルドの結果](https://127.0.0.1:9/badge.svg?branch=main)](https://127.0.0.1:9/ci) と、リンクの字
    [仕様書](spec.md) が並ぶ。

    ![書き込みの要求が届いてから、文書の変更が画面に載るまでの流れを、面・セッション・根のサービスの 3 つに分けて示した長い代替テキストの図](https://127.0.0.1:9/flow.png)

    ![長いサーバーの名前](https://github.com.user-images-and-static-assets.distribution-network-for-documents.\
    example-of-a-long-server-name.localhost:9/a.png)

    <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://dark.localhost:9/logo.png">
    <img src="https://light.localhost:9/logo.png" alt="明暗で替わる画像">
    </picture>

    | 名前 | 図 |
    |---|---|
    | 表の中 | ![セルの図](https://127.0.0.1:9/cell.png) |

    ![読めない画像](missing.png)
    """
}
