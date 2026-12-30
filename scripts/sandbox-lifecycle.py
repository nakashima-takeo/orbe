#!/usr/bin/env python3
"""隔離インスタンスの起動・期限・片付け。sandbox-run.sh が呼ぶ。

  sandbox-lifecycle.py launch <state_dir> <log> [<期限の epoch 秒>]
      <state_dir>/.sandbox/Orbe.app を起動して pid を出す。起動・記録・期限の監視は、呼び出し元から切り離した
      1 つのプロセスが続けて行う。`open` に依頼した起動は取り消せないので、呼び出し元がどこで中断されても、
      起動したインスタンスには必ず記録と期限が付く。同じ state dir で開き直すときは期限を渡さない。最初の起動の
      期限の監視が、state dir がある間は続いている。
  sandbox-lifecycle.py pid <state_dir>
      動いているインスタンスの pid を出す。動いていなければ非 0 で返す。
  sandbox-lifecycle.py swap <state_dir> <新しい .app>
      <state_dir>/.sandbox/Orbe.app を、端末を残したまま入れ替えて開き直す（swap-app.py）。
  sandbox-lifecycle.py stop <state_dir>
      インスタンスと、そこから起動したプロセスを終わらせ、state dir を消す。終わらないプロセスがあれば、
      pid を示して非 0 で返し、state dir は残す。

終わらせる範囲は次の 3 つ。
- インスタンスの coalition に属するプロセス。coalition には LaunchServices の起動ごとに番号が付き、
  子孫は setsid や二重 fork で切り離されても、アプリが終わった後も、同じ番号に属する。開き直すたびに番号が替わり、
  終わった後は番号を調べられないので、動いているうちに、すべて記録しておく。
- 端末ホストの coalition に属するプロセス。端末ホストは LaunchServices から起動されるので、画面側とは別の番号になる。
- コピーの中の実行ファイルで動いているプロセス。常用の Orbe のタブから直接起動されたものは、
  常用の Orbe の coalition に属するので、そのプロセスだけを終わらせる。
"""

import contextlib
import ctypes
import fcntl
import functools
import importlib
import os
import plistlib
import shutil
import signal
import subprocess
import sys
import time

GRACE_SEC = 5
APP = "Contents/MacOS/Orbe"  # コピーの中での相対パス
HOST = "Contents/Helpers/OrbeTerminalHost.app/Contents/MacOS/orbe-terminal-host"

swap_app = importlib.import_module("swap-app")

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


def versions(pid):
    """プロセスの版番号と、起動した親の版番号。版番号は使い回されず、親が先に終わっても替わらない。"""
    # 種別 17 は非公開の PROC_PIDUNIQIDENTIFIERINFO。struct proc_uniqidentifierinfo の p_idversion と p_orig_ppidversion。
    info = (ctypes.c_uint32 * 14)()
    size = libproc.proc_pidinfo(pid, 17, ctypes.c_uint64(0), info, ctypes.sizeof(info))
    return (info[8], info[9]) if size == ctypes.sizeof(info) else (None, None)


def is_launched_app(pid):
    """LaunchServices が起動したアプリか。LaunchServices は、アプリの起動を launchd に任せる。"""
    launchd, _ = versions(1)
    _, parent = versions(pid)
    return launchd is not None and parent == launchd


def processes():
    pids = (ctypes.c_int * 65536)()
    return pids[: libproc.proc_listallpids(pids, ctypes.sizeof(pids))]


def matching(belongs):
    def scan():
        return [pid for pid in processes() if belongs(pid)]

    # 走査が 1 回だけだと、走査の間に子を起動して終了したプロセスがあれば、その子が漏れる。
    return scan() or scan()


def end(belongs):
    """belongs に当てはまるプロセスを終わらせ、残ったものを返す。"""
    for sig in (signal.SIGTERM, signal.SIGKILL):
        signaled, limit = set(), time.monotonic() + GRACE_SEC
        while alive := matching(belongs):
            if time.monotonic() > limit:
                break
            for pid in set(alive) - signaled:
                # root で動く login には送れないが、子が終われば自分で終わる。
                with contextlib.suppress(ProcessLookupError, PermissionError):
                    os.kill(pid, sig)
            signaled.update(alive)
            time.sleep(0.1)
        else:
            return []
    return alive


def end_processes(state_dir):
    copy, apps = copy_path(state_dir), record_running(state_dir, APP)

    def of_host(pid):
        return executable(pid) == copy + HOST or coalition(pid) in hosts

    def belongs(pid):
        return of_host(pid) or executable(pid).startswith(copy) or coalition(pid) in apps

    # 端末ホストは、画面側がつながっている間の SIGTERM を無視する。先に画面側を終わらせる。
    hosts = record_running(state_dir, HOST)
    end(lambda pid: belongs(pid) and not of_host(pid))
    hosts = record_running(state_dir, HOST)
    if alive := end(belongs):
        sys.exit(f"エラー: 終わらないプロセスが残っている（state dir は残す）: {' '.join(map(str, alive))}")


@functools.cache
def boot_session():
    return run("sysctl", "-n", "kern.bootsessionuuid")


def copy_path(state_dir):
    return os.path.join(os.path.realpath(state_dir), ".sandbox", "Orbe.app", "")


def record_path(state_dir, binary):
    return os.path.join(state_dir, ".sandbox", f"{os.path.basename(binary)}-coalitions")


def recorded_coalitions(path):
    """記録した coalition。番号は Mac の再起動で振り直されるので、再起動の前の記録は除く。"""
    if not os.path.exists(path):
        return set()
    with open(path) as record:
        return {int(target) for session, target in map(str.split, record) if session == boot_session()}


def record_running(state_dir, binary):
    """コピーの中の binary で動いているアプリの coalition を記録に足し、記録した番号をすべて返す。"""
    path, app = record_path(state_dir, binary), copy_path(state_dir) + binary
    recorded = recorded_coalitions(path)
    # 直接起動されたものは、常用の Orbe など、起動した側の coalition に入るので、記録しない。
    running = {coalition(pid) for pid in processes() if executable(pid) == app and is_launched_app(pid)}
    found = running - recorded - {None, coalition(os.getpid())}
    if found:
        with open(path, "a") as record:
            record.writelines(f"{boot_session()} {target}\n" for target in found)
    return recorded | found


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
    """起動・入れ替えの開始と、片付けを排他にする。片付けは起動の記録が済むのを待ち、片付けた後の起動は失敗する。"""
    fd = os.open(os.path.join(state_dir, ".sandbox"), os.O_RDONLY)
    fcntl.flock(fd, fcntl.LOCK_EX)
    return fd


def stop(state_dir):
    held = None
    with contextlib.suppress(FileNotFoundError):
        held = lock(state_dir)
    try:
        clean_up(state_dir)
    finally:
        if held is not None:
            os.close(held)


def clean_up(state_dir):
    if not os.path.isdir(state_dir):
        print(f"==> 既に片付いている: {state_dir}")
        return
    if os.path.isdir(os.path.join(state_dir, ".sandbox")):
        end_processes(state_dir)
        # 入れ替え（swap-app.py）の途中だと、終了を待っていた入れ替えが、新しい版を開き直す。
        with open(swap_app.log_path(state_dir), "a") as swap_log:
            fcntl.flock(swap_log, fcntl.LOCK_EX)
            end_processes(state_dir)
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


def running(state_dir):
    """動いているインスタンスの pid。動いていなければ None。"""
    return next(iter(matching(lambda pid: executable(pid) == copy_path(state_dir) + APP)), None)


def open_app(state_dir, log):
    """コピーを起動し、coalition を記録して pid を返す。"""
    app = os.path.join(state_dir, ".sandbox", "Orbe.app")
    session = boot_session()
    if running(state_dir):
        raise RuntimeError("このインスタンスは、まだ動いている")
    command = ["open", "-n"]
    if is_background_only(app):
        command.append("-g")
    run(*command, "--stdout", log, "--stderr", log, app, "--args", "-ApplePersistenceIgnoreState", "YES")
    pid = running(state_dir)
    if pid is None:
        raise RuntimeError("起動したプロセスが見つからない")
    target = coalition(pid)
    if target in (None, coalition(os.getpid())):
        with contextlib.suppress(ProcessLookupError):
            os.kill(pid, signal.SIGKILL)
        raise RuntimeError("起動したプロセスの coalition が、呼び出し元と分かれていない")
    with open(record_path(state_dir, APP), "a") as record:
        record.write(f"{session} {target}\n")
    return pid


def swap(state_dir, new_app):
    target = os.path.join(state_dir, ".sandbox", "Orbe.app")
    with contextlib.suppress(FileNotFoundError):
        held = lock(state_dir)
    if not os.path.isdir(target):
        sys.exit(f"エラー: 隔離インスタンスは片付いている: {state_dir}")
    state_dir, log = swap_app.begin(new_app, target)
    # 入れ替えは、終了の確認に答えるまで待つ。その間も片付けられるようにする。
    os.close(held)
    swap_app.run(new_app, target, state_dir, log)


def launch(state_dir, log, deadline=None):
    state_dir, log = os.path.abspath(state_dir), os.path.abspath(log)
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
    if not reply.isdigit() or deadline is None:
        return

    # 絶対時刻で待つので、Mac がスリープしても期限がずれない。
    while os.path.isdir(state_dir):
        if time.time() >= deadline:
            stop(state_dir)
            return
        with contextlib.suppress(FileNotFoundError):
            for binary in (APP, HOST):
                record_running(state_dir, binary)
        time.sleep(1)


if __name__ == "__main__":
    command, *arguments = sys.argv[1:]
    if command == "launch":
        launch(arguments[0], arguments[1], *map(int, arguments[2:]))
    elif command == "pid":
        print(running(*arguments) or sys.exit("エラー: インスタンスが動いていない"))
    elif command == "swap":
        swap(*map(os.path.abspath, arguments))
    else:
        stop(*arguments)
