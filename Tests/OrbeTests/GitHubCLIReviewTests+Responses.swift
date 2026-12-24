@testable import Orbe

/// 偽 `gh` が返す、レビューのやりとりの読みの答え。
extension GitHubCLIReviewTests {
  func thread(
    _ id: String, line: String = "3", side: String = "RIGHT", subject: String = "LINE",
    outdated: Bool = false
  )
    -> String
  {
    let url = "https://github.com/o/2048/pull/7#discussion_"
    return
      #"{"id":"\#(id)","isResolved":false,"isOutdated":\#(outdated),"path":"a.swift","line":\#(line),"#
      + #""diffSide":"\#(side)","#
      + #""subjectType":"\#(subject)","viewerCanResolve":true,"viewerCanUnresolve":false,"#
      + #""viewerCanReply":true,"comments":{"nodes":[{"id":"C\#(id)","url":"\#(url)C\#(id)","#
      + #""author":{"login":"you"},"body":"b","createdAt":"2026-11-17T01:02:03Z","state":"PENDING","#
      + #""viewerDidAuthor":true,"viewerCanUpdate":true,"viewerCanDelete":true},"#
      + #"{"id":"D\#(id)","url":"\#(url)D\#(id)","author":null,"body":"c","createdAt":"2026-11-17T02:00:00Z","#
      + #""state":"SUBMITTED","viewerDidAuthor":false,"viewerCanUpdate":true,"viewerCanDelete":true}]}}"#
  }

  func threads(_ nodes: [String], next cursor: String?) -> String {
    #"{"nodes":[\#(nodes.joined(separator: ","))],"pageInfo":{"hasNextPage":\#(cursor != nil),"#
      + #""endCursor":"\#(cursor ?? "end")"}}"#
  }

  func firstPage(head: String = "h1", _ page: String) -> String {
    #"{"data":{"repository":{"pullRequest":{"headRefOid":"\#(head)","#
      + #""viewerDidAuthor":true,"reviews":{"nodes":[{"id":"R1","#
      + #""comments":{"totalCount":2}}]},"reviewThreads":\#(page)}}}}"#
  }

  func nextPage(head: String = "h1", _ page: String) -> String {
    #"{"data":{"repository":{"pullRequest":{"headRefOid":"\#(head)","reviewThreads":\#(page)}}}}"#
  }
}
