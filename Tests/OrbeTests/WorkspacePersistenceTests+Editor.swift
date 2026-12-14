import OrbeEditorCore
import XCTest

@testable import Orbe

/// 開いていた文書の永続——`groups[].editor` の形、読めない・空の要素は要素ごと落とすこと、読めない値の寛容 decode（仮の
/// タブが読めなければ仮無しへ）、そして「フィールドを足して encode / decode を忘れる」を検出する全キーの往復。
///
/// 壊れると何が起きるか。再起動で開いていたファイルが戻らない。1 つの連の editor の破損で全 workspace の復元が
/// 消える。仮の文書の項目が壊れただけで開いていた文書が戻らない。新しいフィールドが片方だけに書かれて黙って落ちる。
extension WorkspacePersistenceTests {
  func testGroupStateWritesTheRootAndTheEditor() throws {
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let opened = try enc.encode(
      GroupState(
        root: "/w",
        editor: EditorState(documents: .init(open: ["/w/a.swift", "/w/b.md"], active: "/w/b.md"))))
    XCTAssertEqual(
      String(data: opened, encoding: .utf8),
      #"{"editor":{"active":"/w/b.md","open":["/w/a.swift","/w/b.md"]},"root":"/w"}"#)
  }

  /// エディターの状態が無い・読めない・空の要素は、要素ごと落ちる（その連は文書なしで起きる）。ほかの要素とファイルは
  /// 失わない。知らないキー（`faces` など）は読み飛ばす。
  func testUnreadableEditorDropsOnlyThatGroup() throws {
    let json = """
      {"version":\(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[\
      {"name":"w","rootPath":"/","activeTab":0,"tabs":[{"kind":"terminal","cwd":"/a"}],"groups":[\
      {"root":"/a","editor":"garbage"},\
      {"root":"/b","editor":{"open":["/b/x"]}},\
      {"root":"/c","editor":{"open":[],"active":""}},\
      {"root":"/d","editor":{"open":["/d/x"],"active":"/d/x"}},\
      {"root":"/e","editor":{"open":["/e/x"],"active":"/e/x","preview":7}},\
      {"root":"/f","editor":{"open":["/f/x","/f/y"],"active":"/f/x","preview":"/f/y"}},\
      {"root":"/g","faces":{"editorRatio":0.5,"focus":"editor"}},\
      {"root":"/h","faces":{"editorRatio":1,"focus":"editor"},"editor":{"open":["/h/x"],"active":"/h/x"}}]}]}
      """
    try Data(json.utf8).write(to: workspacesFile())
    let loaded = try XCTUnwrap(WorkspacePersistence.load())
    let groups = loaded.workspaces[0].groups
    XCTAssertEqual(
      groups.map(\.root), ["/d", "/e", "/f", "/h"],
      "型違い・active 欠落・空の列・エディターの状態の無い要素は落ちる")
    XCTAssertEqual(groups[0].editor, EditorState(documents: .init(open: ["/d/x"], active: "/d/x")))
    XCTAssertEqual(
      groups[1].editor, EditorState(documents: .init(open: ["/e/x"], active: "/e/x")),
      "読めない仮の文書は仮無し（列とアクティブは残る）")
    XCTAssertEqual(
      groups[3].editor, EditorState(documents: .init(open: ["/h/x"], active: "/h/x")),
      "知らないキーは読み飛ばす")
    XCTAssertEqual(
      groups[2].editor,
      EditorState(documents: .init(open: ["/f/x", "/f/y"], active: "/f/x", preview: "/f/y")))
  }

  /// 全フィールドを非既定にした TabState（terminal / harness 和集合）・GroupState は、全キーが JSON に現れ、往復で等しい。
  func testEveryCodingKeyRoundTrips() throws {
    let terminalTab = TabState.terminal(
      cwd: "/w", agent: AgentSession(command: "claude", sessionId: "s-1"), explicitTitle: "t")
    let harnessTab = TabState.harness(
      cwd: "/w", conversationId: UUID(), explicitTitle: "h")
    let terminalData = try JSONEncoder().encode(terminalTab)
    let harnessData = try JSONEncoder().encode(harnessTab)
    let terminalObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: terminalData) as? [String: Any])
    let harnessObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: harnessData) as? [String: Any])
    XCTAssertNil(terminalObject[TabState.CodingKeys.conversationId.rawValue])
    XCTAssertNil(harnessObject[TabState.CodingKeys.agent.rawValue])
    let encodedKeys = Set(terminalObject.keys).union(harnessObject.keys)
    XCTAssertEqual(encodedKeys, Set(TabState.CodingKeys.allCases.map(\.rawValue)))
    XCTAssertEqual(try JSONDecoder().decode(TabState.self, from: terminalData), terminalTab)
    XCTAssertEqual(try JSONDecoder().decode(TabState.self, from: harnessData), harnessTab)

    let group = GroupState(
      root: "/w",
      editor: EditorState(
        documents: .init(open: ["/w/a"], active: "/w/a", preview: "/w/a"), screen: .pullRequest,
        search: SearchQuery(pattern: "p", matchCase: true, wholeWord: true, isRegex: true)))
    let data = try JSONEncoder().encode(group)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    for key in GroupState.CodingKeys.allCases {
      XCTAssertNotNil(object[key.rawValue], "\(key) が encode に現れない")
    }
    let editor = try XCTUnwrap(object["editor"] as? [String: Any])
    for key in EditorState.CodingKeys.allCases {
      XCTAssertNotNil(editor[key.rawValue], "editor.\(key) が encode に現れない")
    }
    XCTAssertEqual(try JSONDecoder().decode(GroupState.self, from: data), group)
  }

  /// 検索の問いだけのエディターの状態も書き、文書と問いは互いに独立に読めなければ落とす（既定へ）。
  func testTheSearchQueryIsWrittenAndReadIndependentlyOfTheDocuments() throws {
    let query = SearchQuery(pattern: "needle", isRegex: true)
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let written = try enc.encode(GroupState(root: "/w", editor: EditorState(search: query)))
    XCTAssertEqual(
      String(data: written, encoding: .utf8),
      #"{"editor":{"search":{"isRegex":true,"matchCase":false,"pattern":"needle","wholeWord":false}},"root":"/w"}"#
    )

    let search = #"{"pattern":"needle","isRegex":true}"#
    let json = """
      {"version":\(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[\
      {"name":"w","rootPath":"/","activeTab":0,"tabs":[{"kind":"terminal","cwd":"/a"}],"groups":[\
      {"root":"/a","editor":{"search":\(search)}},\
      {"root":"/b","editor":{"open":"garbage","search":\(search)}},\
      {"root":"/c","editor":{"open":["/c/x"],"active":"/c/x","search":"garbage"}}]}]}
      """
    try Data(json.utf8).write(to: workspacesFile())
    let groups = try XCTUnwrap(WorkspacePersistence.load()).workspaces[0].groups
    XCTAssertEqual(groups[0].editor, EditorState(search: query), "問いだけでも戻る")
    XCTAssertEqual(groups[1].editor, EditorState(search: query), "読めない文書は問いを巻き込まない")
    XCTAssertEqual(
      groups[2].editor, EditorState(documents: .init(open: ["/c/x"], active: "/c/x")),
      "読めない問いは既定へ（文書は残る）")
  }
}
