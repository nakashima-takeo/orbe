import Foundation
import OrbeTestSupport

extension HarnessTestSupport {
  /// CPython の `read(0)` 突入直前に届いたシグナルが次入力まで遅延する窓を塞ぐ
  /// `signal.set_wakeup_fd` + `select` ベースの行イテレータ定義。
  static let signalSafeStdinReader = """
    import os as _os, select as _select, signal as _signal
    _wake_r, _wake_w = _os.pipe()
    _os.set_blocking(_wake_r, False)
    _os.set_blocking(_wake_w, False)
    _signal.set_wakeup_fd(_wake_w, warn_on_full_buffer=False)
    def iter_stdin_lines():
      _buf = b""
      while True:
        while b"\\n" in _buf:
          _line, _buf = _buf.split(b"\\n", 1)
          yield _line.decode("utf-8")
        _r, _, _ = _select.select([0, _wake_r], [], [])
        if _wake_r in _r:
          try:
            _os.read(_wake_r, 64)
          except BlockingIOError:
            pass
        if 0 in _r:
          _chunk = _os.read(0, 65536)
          if not _chunk:
            if _buf:
              yield _buf.decode("utf-8")
            return
          _buf += _chunk
    """

  static func makePythonScript(named name: String, body: String) throws -> String {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    let script = "#!/usr/bin/env python3\nimport signal\nsignal.alarm(30)\n" + body
    try Data(script.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url.path
  }
}
