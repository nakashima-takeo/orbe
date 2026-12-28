#!/usr/bin/env python3
"""制御 API（control.sock）へ JSON-RPC を 1 件送信し、result を JSON で出力する。

control_rpc.py <sock> <method> <params-json> <timeout-sec>
"""

import json
import socket
import sys


class RPCError(RuntimeError):
    def __init__(self, error):
        super().__init__(json.dumps(error, ensure_ascii=False))
        self.code = error["code"]


def call(sock_path, method, params, timeout):
    request = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params}
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(timeout)
        sock.connect(sock_path)
        sock.sendall((json.dumps(request) + "\n").encode())
        # Orbe は、送信側が先に閉じた接続には応答しない。応答の改行まで受け取ってから閉じる。
        with sock.makefile("rb") as stream:
            line = stream.readline()
    if not line.endswith(b"\n"):
        raise ConnectionError("control.sock: 応答の改行前に切断された")
    response = json.loads(line)
    if response.get("id") != request["id"]:
        raise RuntimeError("control.sock: 応答の id が一致しない")
    if "error" in response:
        raise RPCError(response["error"])
    return response.get("result")


def main(sock_path, method, params, timeout):
    try:
        result = call(sock_path, method, json.loads(params), float(timeout))
    except (OSError, RuntimeError) as error:
        sys.exit(str(error))
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main(*sys.argv[1:])
