#!/usr/bin/env python3
"""開発版の Orbe を、端末を残したまま新しい .app に入れ替えて開き直す。

使い方: swap-app.py <新しい .app> <入れ替え先の .app>
"""

import contextlib
import ctypes
import fcntl
import os
import plistlib
import select
import shutil
import signal
import subprocess
import sys
import time

import control_rpc

OPEN = ("open", "-n")
REQUEST_LIMIT_SEC = 30
EXIT_LIMIT_SEC = 20
POLL_SEC = 0.1
RENAME_SWAP = 2
METHOD_NOT_FOUND = -32601
SUCCEEDED = b"1"
INTERRUPTS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)

libc = ctypes.CDLL(None, use_errno=True)


def read_info(app):
    with open(os.path.join(app, "Contents", "Info.plist"), "rb") as file:
        return plistlib.load(file)


def identity(app):
    info = read_info(app)
    bundle_id = info["CFBundleIdentifier"]
    isolated = info.get("LSEnvironment", {}).get("ORBE_STATE_DIR")
    return bundle_id, isolated or os.path.expanduser(f"~/Library/Application Support/{bundle_id}")


def is_running(state_dir):
    try:
        fd = os.open(os.path.join(state_dir, "instance.lock"), os.O_RDONLY)
    except FileNotFoundError:
        return False
    try:
        fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
        return False
    except BlockingIOError:
        return True
    finally:
        os.close(fd)


def request_quit(state_dir, name):
    sock_path = os.path.join(state_dir, "control.sock")
    deadline = time.monotonic() + REQUEST_LIMIT_SEC
    while (remaining := deadline - time.monotonic()) > 0:
        if not is_running(state_dir):
            return
        try:
            # 終了の要求には、確認の画面に人が答えるまで応答が無い。固まっているかは、先に別の要求で確かめる。
            with contextlib.suppress(control_rpc.RPCError):
                control_rpc.call(sock_path, "list_workspaces", {}, remaining)
            asked = time.monotonic()
            try:
                accepted = control_rpc.call(sock_path, "quit_for_update", {}, None)["accepted"]
            finally:
                deadline += time.monotonic() - asked
        except OSError:
            time.sleep(POLL_SEC)
            continue
        except control_rpc.RPCError as error:
            if error.code == METHOD_NOT_FOUND:
                sys.exit(
                    f"エラー: 起動中の {name} は、更新のための終了に対応していません。"
                    f"⌘Q で終了し、{name} の外のターミナルから、もう一度実行してください。"
                )
            sys.exit(f"エラー: {name} が終了の要求を拒否しました: {error}")
        if not accepted:
            sys.exit(
                f"エラー: {name} の終了が取り消されたか、ほかの終了の確認が出ているため、入れ替えていません。"
                "確認の画面を閉じてから、もう一度実行してください。"
            )
        return
    sys.exit(
        f"エラー: {REQUEST_LIMIT_SEC} 秒の間、{name} に終了を頼めませんでした。"
        f"{name} が応答するかを確かめて、もう一度実行してください。"
    )


def wait_for_exit(state_dir, name):
    for _ in range(round(EXIT_LIMIT_SEC / POLL_SEC)):
        if not is_running(state_dir):
            return
        time.sleep(POLL_SEC)
    sys.exit(
        f"エラー: {name} が {EXIT_LIMIT_SEC} 秒の間に終わらなかったため、入れ替えていません。"
        "終わったことを確かめて、もう一度実行してください。"
    )


def exchange(staged, target):
    if not os.path.lexists(target):
        os.rename(staged, target)
    elif libc.renamex_np(os.fsencode(staged), os.fsencode(target), RENAME_SWAP) != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), target)


def is_background_only(app):
    value = read_info(app).get("LSBackgroundOnly")
    return value is True or (isinstance(value, str) and value.strip().lower() in ("1", "true", "yes"))


def open_command(app, *options):
    """背景専用の .app を前面に出さず、macOS の状態復元の確認でも止まらずに開くコマンド。"""
    background = ["-g"] if is_background_only(app) else []
    return [*OPEN, *background, *options, app, "--args", "-ApplePersistenceIgnoreState", "YES"]


def launch(app):
    # open は自分の環境変数をアプリに渡す。実行元が Orbe のタブだと、その ORBE_STATE_DIR が別の state を開かせる。
    return subprocess.run(open_command(app), env={}).returncode == 0


def stage(new_app, target):
    # 名前を .app で終わらせると、macOS が 2 つ目の Orbe として登録する。
    staged = os.path.join(os.path.dirname(target), f".{os.path.basename(target)}.swap")
    if os.path.lexists(staged):
        shutil.rmtree(staged)
    try:
        if subprocess.run(["cp", "-RHc", new_app, staged]).returncode != 0:
            sys.exit(f"エラー: {new_app} を {os.path.dirname(target)} にコピーできませんでした。")
    except BaseException:
        shutil.rmtree(staged, ignore_errors=True)
        raise
    return staged


def swap(staged, target, state_dir):
    name = os.path.splitext(os.path.basename(target))[0]
    try:
        if is_running(state_dir):
            print(f"==> {name} の終了を待機")
            print(
                f"{name} に確認の画面が出ていれば、答えてください。答えるまで待ちます。"
                "入れ替えをやめるときは、その画面で取り消してください。⌃C で止まるのは、この表示だけです。"
            )
            request_quit(state_dir, name)
            wait_for_exit(state_dir, name)
        print(f"==> 入れ替え: {target}")
        try:
            exchange(staged, target)
        except OSError as error:
            reopened = ""
            if os.path.lexists(target):
                reopened = "前の版を開き直しました。" if launch(target) else "前の版も開けませんでした。"
            sys.exit(f"エラー: 入れ替えに失敗しました。{reopened}{error}")
    except BaseException:
        shutil.rmtree(staged, ignore_errors=True)
        raise
    print("==> 起動")
    replaced = os.path.lexists(staged)
    if not launch(target):
        kept = f"前の版は {staged} に残しています。" if replaced else ""
        sys.exit(f"エラー: {target} を開けませんでした。{kept}")
    if replaced:
        try:
            shutil.rmtree(staged)
        except OSError as error:
            print(f"警告: 前の版を削除できませんでした: {error}")
    print("==> 完了")


def detach(work, log):
    done, report = os.pipe()
    sys.stdout.flush()
    if os.fork():
        # 開いたままだと、表示が止まっている間、入れ替えが終わってもロックが外れない。
        os.close(log)
        os.close(report)
        os.wait()
        return done
    os.setsid()
    # 親を launchd に替える。親子関係をたどってプロセスを停止する実行元の、停止対象からも外れる。
    if os.fork():
        os._exit(0)
    os.close(done)
    null = os.open(os.devnull, os.O_RDONLY)
    for source, fd in ((null, 0), (log, 1), (log, 2)):
        os.dup2(source, fd)
    sys.stdout.reconfigure(line_buffering=True)
    work()
    # 知らせを受けた実行元は、すぐに次の入れ替えを始めることがある。
    fcntl.flock(log, fcntl.LOCK_UN)
    with contextlib.suppress(BrokenPipeError):
        os.write(report, SUCCEEDED)
    sys.exit()


def follow(done, log):
    finished = False
    while True:
        while chunk := os.read(log, 65536):
            sys.stdout.buffer.write(chunk)
        sys.stdout.flush()
        if finished:
            return os.read(done, 1) == SUCCEEDED
        finished = bool(select.select([done], [], [], POLL_SEC)[0])


def log_path(state_dir):
    return os.path.join(state_dir, "swap.log")


def begin(new_app, target):
    """ほかの入れ替えと排他にして、state の場所と、経過を書くファイルを返す。"""
    bundle_id, state_dir = identity(new_app)
    if os.path.lexists(target) and identity(target) != (bundle_id, state_dir):
        sys.exit("エラー: 新しい .app と入れ替え先とで、bundle ID か state の場所が違います。")
    os.makedirs(state_dir, exist_ok=True)
    log = os.open(log_path(state_dir), os.O_RDWR | os.O_CREAT | os.O_APPEND, 0o600)
    try:
        fcntl.flock(log, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit(f"エラー: {target} の入れ替えは、すでに実行中です。経過は {log_path(state_dir)} にあります。")
    os.ftruncate(log, 0)
    return state_dir, log


def run(new_app, target, state_dir, log):
    preparing = f"==> 準備: {new_app}\n"
    os.write(log, preparing.encode())
    print(preparing, end="", flush=True)
    # コピーの途中で終わると、作りかけを消せない。切り離しが済む前の中断は、入れ替えの側にも届く。
    signal.pthread_sigmask(signal.SIG_BLOCK, INTERRUPTS)
    # 実行元は、この処理が終わると new_app を消すことがある。切り離した後は読まない。
    staged = stage(new_app, target)
    if not signal.sigpending().isdisjoint(INTERRUPTS):
        shutil.rmtree(staged)
        # 保留していた中断が届き、ここで終わる。
        signal.pthread_sigmask(signal.SIG_UNBLOCK, INTERRUPTS)
    reader = os.open(log_path(state_dir), os.O_RDONLY)
    os.lseek(reader, 0, os.SEEK_END)
    done = detach(lambda: swap(staged, target, state_dir), log)
    try:
        signal.pthread_sigmask(signal.SIG_UNBLOCK, INTERRUPTS)
        succeeded = follow(done, reader)
    except KeyboardInterrupt:
        sys.exit(f"表示を止めました。入れ替えは続いています。経過は {log_path(state_dir)} にあります。")
    sys.exit(0 if succeeded else 1)


def main(new_app, target):
    new_app, target = os.path.abspath(new_app), os.path.abspath(target)
    run(new_app, target, *begin(new_app, target))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
