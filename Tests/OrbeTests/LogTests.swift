import Foundation
import OrbeEditorCore
import OrbeTerminalHost
import SQLite3
import XCTest

@testable import Orbe

final class LogTests: OrbeTestCase {
  private let path = "/Users/private-user/private-repository/secret.txt"

  func testPublicSummaryKeepsTheCocoaCauseWithoutFileOrDescription() {
    let error = CocoaError(
      .fileReadNoPermission, userInfo: [NSFilePathErrorKey: path, NSLocalizedDescriptionKey: path])
    XCTAssertEqual(Log.errorSummary(error), "\(NSCocoaErrorDomain) \(error.code.rawValue)")
  }

  func testPublicSummaryStopsAfterThreeCausesAndExplainsPOSIXFailures() {
    let fourth = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))
    let posix = NSError(
      domain: NSPOSIXErrorDomain, code: Int(EACCES),
      userInfo: [NSUnderlyingErrorKey: fourth, NSFilePathErrorKey: path])
    let url = NSError(
      domain: NSURLErrorDomain, code: -1001,
      userInfo: [NSUnderlyingErrorKey: posix, NSLocalizedFailureReasonErrorKey: path])
    let error = NSError(
      domain: NSCocoaErrorDomain, code: 256, userInfo: [NSUnderlyingErrorKey: url])

    let cause = Log.posixSummary(EACCES)
    XCTAssertEqual(cause, "\(NSPOSIXErrorDomain) \(EACCES) (Permission denied)")
    XCTAssertEqual(
      Log.errorSummary(error),
      "\(NSCocoaErrorDomain) 256 (underlying: \(NSURLErrorDomain) -1001 (underlying: \(cause)))")
  }

  func testUntrustedDomainAndDetailsArePrivate() {
    let error = NSError(
      domain: path, code: 47, userInfo: [NSLocalizedDescriptionKey: path])
    XCTAssertEqual(Log.errorSummary(error), "\(String(reflecting: type(of: error))) 47")
  }

  func testAPNsTransportSummaryExcludesTheFailingURLAndDeviceToken() throws {
    let token = String(repeating: "ab", count: 32)
    let url = try XCTUnwrap(URL(string: "https://api.push.apple.com/3/device/\(token)"))
    let error = NSError(
      domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
      userInfo: [NSURLErrorFailingURLErrorKey: url, NSLocalizedDescriptionKey: url.absoluteString])
    XCTAssertEqual(Log.errorSummary(error), "\(NSURLErrorDomain) \(NSURLErrorTimedOut)")
  }

  func testAPNsResultKindsExcludeTheResponseAndTimestamp() {
    let cases: [(APNsResult, String)] = [
      (.sent, "sent"),
      (.tokenExpired(reason: path), "tokenExpired"),
      (.keyRejected(reason: path), "keyRejected"),
      (
        .destinationInvalid(reason: path, since: Date(timeIntervalSince1970: 42)),
        "destinationInvalid"
      ),
      (.serverFailed(reason: path), "serverFailed"),
      (.retry(reason: path), "retry"),
      (.undeliverable(reason: path), "undeliverable"),
    ]
    for (result, kind) in cases {
      XCTAssertEqual(result.logPublicKind, kind)
    }
  }

  func testACPSummariesKeepCauseCodesWithoutPathsOrResponseData() {
    let data = HarnessJSONValue.object(["detail": .array([.string(path)])])
    let effort = HarnessUnavailableEffort(
      kind: .codex, model: path, effort: path, selectable: [path])
    let cases: [(HarnessACPError, String)] = [
      (.executableNotFound(path), "executableNotFound"),
      (.spawnFailed(executable: path, errno: EACCES), "spawnFailed: \(Log.posixSummary(EACCES))"),
      (.unsupportedProtocolVersion(data), "unsupportedProtocolVersion"),
      (.unsupportedCapability(.resume), "unsupportedCapability(resume)"),
      (.invalidResponse(method: path, detail: path), "invalidResponse"),
      (.rpcError(method: path, code: -32602, message: path, data: data), "rpcError(-32602)"),
      (.modelOptionUnavailable(requested: path), "modelOptionUnavailable"),
      (.effortUnavailable(effort), "effortUnavailable"),
      (.approvalModeUnavailable(preferred: [path], detail: path), "approvalModeUnavailable"),
      (
        .processExited(.init(cause: nil, exitCode: 42, signal: nil, stderrTail: path)),
        "processExited exitCode 42"
      ),
      (
        .processExited(
          .init(cause: .stdinBroken(EPIPE), exitCode: nil, signal: SIGTERM, stderrTail: path)),
        "processExited stdinBroken: \(Log.posixSummary(EPIPE)) signal \(SIGTERM)"
      ),
      (.connectionClosed, "connectionClosed"),
    ]
    for (error, summary) in cases {
      XCTAssertEqual(Log.errorSummary(error), summary)
    }
  }

  @MainActor
  func testRewindDetailsLimitMessagesAndExcludeArbitraryJSON() {
    let data = HarnessJSONValue.object(["detail": .string(path)])
    let failure = HarnessACPError.rpcError(
      method: "session/fork", code: -32602, message: "\u{1B}[31m拒否\u{1B}[0m", data: data)
    XCTAssertEqual(
      HarnessHub.rewindFailureDetail(failure), "ACP RPC エラー（session/fork, code -32602）: 拒否")
    XCTAssertEqual(
      HarnessHub.rewindFailureDetail(HarnessACPError.unsupportedProtocolVersion(data)),
      "未対応の ACP プロトコルバージョンです。")
    let detail = "先頭" + String(repeating: "e\u{301}", count: 10_000)
    let long = HarnessACPError.invalidResponse(method: "initialize", detail: detail)
    let message = HarnessHub.rewindFailureDetail(long)
    XCTAssertLessThanOrEqual(message.unicodeScalars.count, HarnessTextSanitizer.maxToolTitleLimit)
    XCTAssertTrue(message.contains(detail.prefix(10)))
  }

  func testPublicErrorKindsExcludeUserContent() {
    let url = URL(fileURLWithPath: path)
    let cases: [(any Error, String)] = [
      (EditorDocumentError.unreadable(url), "unreadable"),
      (EditorDocumentError.notUTF8(url), "notUTF8"),
      (EditorDocumentError.diskChanged(url), "diskChanged"),
      (StateDatabase.MigrationMismatch.foreignKeys(tables: path), "foreign keys are broken"),
      (StateDatabase.MigrationMismatch.schema(version: 5), "the tables differ from version 5"),
      (JobStoreError.failed(path), "failed"),
      (JobStoreError.unavailable(path), "unavailable"),
      (JobStoreError.versionMismatch(current: 2), "versionMismatch(2)"),
      (HarnessStoreError.invalidConversationId(path), "invalidConversationId"),
      (HarnessStoreError.invalidSyncBatch(path), "invalidSyncBatch"),
      (HarnessStoreError.operationFailed(.message(path)), "operationFailed"),
      (HarnessStoreError.databaseUnavailable(path), "databaseUnavailable"),
      (HarnessConfigStoreError.invalidPluginName(path), "validationError"),
      (HarnessConfigStoreError.operationFailed(.message(path)), "operationFailed"),
      (HarnessConfigStoreError.databaseUnavailable(path), "databaseUnavailable"),
      (HarnessAdapterError.unsafeManagedPath(path), "unsafeManagedPath"),
      (HarnessAdapterError.corruptManagedAdapter(.claude, path), "corruptManagedAdapter(claude)"),
      (HarnessAdapterError.adapterNotInstalled(.agy), "adapterNotInstalled(agy)"),
      (HarnessAdapterError.missingNodeRuntime(.codex), "missingNodeRuntime(codex)"),
      (HarnessAdapterError.ioFailure(path), "ioFailure"),
      (HarnessAdapterError.invalidRelativePath(path), "invalidRelativePath"),
      (HarnessAdapterError.invalidCustomCommand(.codex, path), "adapterError"),
      (RelayFailure.receiverFailed(path), "receiverFailed"),
      (RelayFailure.accountNotAuthorized(name: path), "accountNotAuthorized"),
      (RelayFailure.notSaved(path), "notSaved"),
      (
        CloudflareRejection(status: 403, code: "10000", message: path), "rejected HTTP 403 10000"
      ),
      (CloudflareRejection.unexpectedResponse, "rejected unexpected_response"),
    ]
    for (error, kind) in cases {
      XCTAssertEqual(Log.errorSummary(error), kind, "\(type(of: error))")
    }
  }

  func testHarnessStoreSummariesDistinguishSQLiteErrorsFromIdenticalText() {
    let failure = SQLiteError(code: 1811, message: "blocked")
    let text = "SQLite 1811: blocked"
    let cases: [(any Error, any Error)] = [
      (
        HarnessConfigStoreError.operationFailed(.sqlite(failure)),
        HarnessConfigStoreError.operationFailed(.message(text))
      ),
      (
        HarnessStoreError.operationFailed(.sqlite(failure)),
        HarnessStoreError.operationFailed(.message(text))
      ),
    ]
    for (sqlite, message) in cases {
      XCTAssertEqual(Log.errorSummary(sqlite), "SQLite 1811: constraint failed")
      XCTAssertEqual(Log.errorSummary(message), "operationFailed")
      XCTAssertEqual("\(sqlite)", "operationFailed(\"SQLite 1811: blocked\")")
      XCTAssertEqual("\(message)", "\(sqlite)")
      XCTAssertEqual(message.localizedDescription, sqlite.localizedDescription)
    }
  }

  func testDataValidationAndSQLiteCorruptionHaveDistinctSummariesForIdenticalDetails() {
    let sqlite = SQLiteError(code: SQLITE_CORRUPT, message: path)
    XCTAssertEqual(Log.errorSummary(sqlite), "SQLite 11: database disk image is malformed")
    XCTAssertEqual(String(describing: sqlite), "SQLite 11: \(path)")
    XCTAssertTrue(sqlite.isBroken)

    for error in [HarnessConversationDatabase.corrupt(path), HarnessConfigDatabase.corrupt(path)] {
      XCTAssertEqual(Log.errorSummary(error), "dataValidationFailed")
      XCTAssertEqual(error.code, sqlite.code)
      XCTAssertEqual(String(describing: error), String(describing: sqlite))
      XCTAssertTrue(error.isBroken)
    }
  }

  func testSQLiteAndJobFailuresExposeTheCodeButKeepDiagnosticTextPrivate() {
    let failure = SQLiteError(code: SQLITE_FULL, message: path)
    let job = JobStoreError.sqlite(failure)
    let summary = "SQLite \(SQLITE_FULL): database or disk is full"
    XCTAssertEqual(Log.errorSummary(failure), summary)
    XCTAssertEqual(Log.errorSummary(job), summary)
    XCTAssertEqual(job.description, "SQLite \(SQLITE_FULL): \(path)")
    XCTAssertEqual(JobStoreError.failed(path).description, path)
  }

  func testHostStartupIdentifiesTheFailedOperationWithoutTheSocketOrLockPath() {
    let lock = HostInstance.StartFailure.lock(reason: .open(EACCES), path: path)
    let socket = HostInstance.StartFailure.listen(code: EADDRINUSE, path: path)
    XCTAssertEqual(lock.logPublicSummary, "open: \(Log.posixSummary(EACCES))")
    XCTAssertEqual(socket.logPublicSummary, "listen: \(Log.posixSummary(EADDRINUSE))")
  }
}
