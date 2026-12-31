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
    let summary = Log.errorSummary(error)
    XCTAssertTrue(summary.contains("47"))
    XCTAssertFalse(summary.contains(path))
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
      (HarnessStoreError.operationFailed(path), "operationFailed"),
      (HarnessStoreError.databaseUnavailable(path), "databaseUnavailable"),
      (HarnessConfigStoreError.invalidPluginName(path), "validationError"),
      (HarnessConfigStoreError.operationFailed(path), "operationFailed"),
      (HarnessConfigStoreError.databaseUnavailable(path), "databaseUnavailable"),
      (HarnessAdapterError.unsafeManagedPath(path), "unsafeManagedPath"),
      (HarnessAdapterError.corruptManagedAdapter(.claude, path), "corruptManagedAdapter(claude)"),
      (HarnessAdapterError.ioFailure(path), "ioFailure"),
      (HarnessAdapterError.invalidRelativePath(path), "invalidRelativePath"),
      (HarnessAdapterError.invalidCustomCommand(.codex, path), "adapterError"),
    ]
    for (error, kind) in cases {
      XCTAssertEqual(Log.errorSummary(error), kind, "\(type(of: error))")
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
