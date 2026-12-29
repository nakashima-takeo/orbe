#!/usr/bin/env python3
"""隔離インスタンスの起動・期限・片付け。sandbox-run.sh が呼ぶ。

  sandbox-lifecycle.py launch <state_dir> <log> <期限の epoch 秒>
      <state_dir>/.sandbox/Orbe.app を起動して pid を出す。起動・記録・期限の監視は、呼び出し元から切り離した
      1 つのプロセスが続けて行う。`open` に依頼した起動は取り消せないので、呼び出し元がどこで中断されても、
      起動したインスタンスには必ず記録と期限が付く。
  sandbox-lifecycle.py stop <state_dir>
      インスタンスと、そこから起動したプロセスを終わらせ、state dir を消す。終わらないプロセスがあれば、
      pid を示して非 0 で返し、state dir は残す。

終わらせる範囲は次の 2 つ。
- 起動したインスタンスの coalition に属するプロセス。coalition には LaunchServices の起動ごとに番号が付き、
  子孫は setsid や二重 fork で切り離されても、アプリが終わった後も、同じ番号に属する。
- コピーの中の実行ファイルで動いているプロセス。人が終了して開き直したインスタンスは、別の coalition になる。
  その coalition 全体には広げない。コピーの中の実行ファイルを常用の Orbe のタブから起動すると、そのプロセスは
  常用の Orbe の coalition に属し、広げると常用の Orbe ごと終わるため。
"""

import contextlib
import ctypes
import fcntl
import os
import plistlib
import shutil
import signal
import subprocess
import sys
import time

GRACE_SEC = 5

libproc = ctypes.CDLL("/usr/lib/libproc.dylib")


def run(*argv):
    done = subprocess.run(argv, capture_output=True, text=True)
    if done.returncode:
        raise RuntimeError(f"{argv[0]} が終了コード {done.returncode} を返した {done.stderr.strip()}".rstrip())
    return done.stdout.strip()


def coalition(pid):
    """属する coalition の番号。読めなければ None。"""
    # 種別 20 は非公開の PROC_PIDCOALITIONINFO。struct proc_pidcoalitioninfo の先頭が resource coalition の番号。
    info = (ctypes.c_uint64 * 5)()
    size = libproc.proc_pidinfo(pid, 20, ctypes.c_uint64(0), info, ctypes.sizeof(info))
    return info[0] if size == ctypes.sizeof(info) else None


def executable(pid):
    """実行ファイルのパス。読めなければ空文字列。"""
    path = ctypes.create_string_buffer(4096)  # PROC_PIDPATHINFO_MAXSIZE
    libproc.proc_pidpath(pid, path, ctypes.sizeof(path))
    return os.fsdecode(path.value)


def members(target, copy):
    def belongs(pid):
        return (target is not None and coalition(pid) == target) or executable(pid).startswith(copy)

    def scan():
        return [pid for pid in map(int, run("ps", "-axo", "pid=").split()) if belongs(pid)]

    # 走査が 1 回だけだと、走査の間に子を起動して終了したプロセスがあれば、その子が漏れる。
    return scan() or scan()


def end_processes(target, copy):
    for sig in (signal.SIGTERM, signal.SIGKILL):
        signaled, limit = set(), time.monotonic() + GRACE_SEC
        while alive := members(target, copy):
            if time.monotonic() > limit:
                break
            for pid in set(alive) - signaled:
                # root で動く login には送れないが、子が終われば自分で終わる。
                with contextlib.suppress(ProcessLookupError, PermissionError):
                    os.kill(pid, sig)
            signaled.update(alive)
            time.sleep(0.1)
        else:
            return
    sys.exit(f"エラー: 終わらないプロセスが残っている（state dir は残す）: {' '.join(map(str, alive))}")


def boot_session():
    return run("sysctl", "-n", "kern.bootsessionuuid")


def record_path(state_dir):
    return os.path.join(state_dir, ".sandbox", "coalition")


def recorded_coalition(state_dir):
    """起動したインスタンスの coalition。起動の前に中断したときと、番号が振り直される Mac の再起動の後は None。"""
    if not os.path.exists(record_path(state_dir)):
        return None
    with open(record_path(state_dir)) as record:
        session, target = record.read().split()
    return int(target) if session == boot_session() else None


def remove(state_dir):
    # .sandbox は最後に消す。途中で止まっても、もう一度 stop すれば続きから片付く。
    for name in set(os.listdir(state_dir)) - {".sandbox"}:
        path = os.path.join(state_dir, name)
        if os.path.isdir(path) and not os.path.islink(path):
            shutil.rmtree(path)
        else:
            os.unlink(path)
    shutil.rmtree(state_dir)


def lock(state_dir):
    """起動と片付けを排他にする。片付けは起動の記録が済むのを待ち、片付けた後の起動は失敗する。"""
    fd = os.open(os.path.join(state_dir, ".sandbox"), os.O_RDONLY)
    fcntl.flock(fd, fcntl.LOCK_EX)
    return fd


def stop(state_dir):
    with contextlib.suppress(FileNotFoundError):
        lock(state_dir)
    if not os.path.isdir(state_dir):
        print(f"==> 既に片付いている: {state_dir}")
        return
    if os.path.isdir(os.path.join(state_dir, ".sandbox")):
        copy = os.path.join(os.path.realpath(state_dir), ".sandbox", "Orbe.app", "")
        end_processes(recorded_coalition(state_dir), copy)
        remove(state_dir)
    else:
        # .sandbox を作る前に中断した state dir は空なので、rmdir で消える。
        try:
            os.rmdir(state_dir)
        except OSError as error:
            sys.exit(f"エラー: 隔離インスタンスの state dir ではないので消さない（.sandbox が無い）: {error}")
    print(f"==> 片付け完了: {state_dir}")


def is_background_only(app):
    with open(os.path.join(app, "Contents", "Info.plist"), "rb") as info:
        value = plistlib.load(info).get("LSBackgroundOnly")
    return value is True or (isinstance(value, str) and value.strip().lower() in ("1", "true", "yes"))


def open_app(state_dir, log):
    """コピーを起動し、coalition を記録して pid を返す。"""
    app = os.path.join(state_dir, ".sandbox", "Orbe.app")
    session = boot_session()
    command = ["open", "-n"]
    if is_background_only(app):
        command.append("-g")
    run(*command, "--stdout", log, "--stderr", log, app, "--args", "-ApplePersistenceIgnoreState", "YES")
    pid = int(run("pgrep", "-of", f"{app}/Contents/MacOS/"))
    target = coalition(pid)
    if target in (None, coalition(os.getpid())):
        with contextlib.suppress(ProcessLookupError):
            os.kill(pid, signal.SIGKILL)
        raise RuntimeError("起動したプロセスの coalition が、呼び出し元と分かれていない")
    with open(record_path(state_dir), "w") as record:
        record.write(f"{session} {target}")
    return pid


def launch(state_dir, log, deadline):
    held = lock(state_dir)
    reader, writer = os.pipe()
    if os.fork():
        os.close(writer)
        with os.fdopen(reader) as pipe:
            reply = pipe.read()
        if not reply.isdigit():
            sys.exit(f"エラー: {reply}")
        print(reply)
        return

    os.close(reader)
    os.setsid()
    os.chdir("/")
    null = os.open(os.devnull, os.O_RDWR)
    for fd in (0, 1, 2):
        os.dup2(null, fd)
    try:
        reply = str(open_app(state_dir, log))
    except (OSError, RuntimeError) as error:
        reply = str(error)
    os.close(held)
    with contextlib.suppress(BrokenPipeError):
        os.write(writer, reply.encode())
    os.close(writer)
    if not reply.isdigit():
        return

    # 絶対時刻で待つので、Mac がスリープしても期限がずれない。
    while os.path.isdir(state_dir):
        if time.time() >= deadline:
            stop(state_dir)
            return
        time.sleep(1)


if __name__ == "__main__":
    command, *arguments = sys.argv[1:]
    if command == "launch":
        launch(arguments[0], arguments[1], int(arguments[2]))
    else:
        stop(*arguments)
