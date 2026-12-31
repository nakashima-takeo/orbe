import XCTest

enum SavedWorkspaces {
  static func fixture() throws -> Data {
    try Data(
      contentsOf: XCTUnwrap(Bundle.module.resourceURL)
        .appendingPathComponent("Fixtures/workspaces-v5.json"))
  }

  // 前面の workspace の最終使用日時は、開くたびに進む。
  static func comparable(_ data: Data) throws -> String {
    var file = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var workspaces = try XCTUnwrap(file["workspaces"] as? [[String: Any]])
    workspaces[try XCTUnwrap(file["activeWorkspace"] as? Int)]["lastUsedAt"] = nil
    file["workspaces"] = workspaces
    let json = try JSONSerialization.data(
      withJSONObject: file, options: [.prettyPrinted, .sortedKeys])
    return try XCTUnwrap(String(data: json, encoding: .utf8))
  }
}
