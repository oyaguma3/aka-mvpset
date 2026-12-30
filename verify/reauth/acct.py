#!/usr/bin/env python3
"""Accounting-Request を 1 つ送り、Accounting-Response を待つ（verify/reauth の検証環境用。標準ライブラリだけ）。

  python3 -I acct.py <宛先 host:port> <共有シークレット> <start|interim|stop> <User-Name> <Acct-Session-Id> [Class] [秒] [受信オクテット] [送信オクテット]

AP の役として、エッジの代わりの radsecproxy（UDP）に送る。User-Name に仮名や再認証 ID を入れて、aka-radius が IMSI を決められるかを確かめる。
環境変数 ACCT_CUI・ACCT_OPERATOR_NAME を渡すと、Chargeable-User-Identity（89）と Operator-Name（126）を付ける
（AP は Access-Accept で受け取った CUI を Accounting に付ける）。
応答が来れば 0、来なければ 1 で終わる。
"""
import hashlib
import os
import socket
import struct
import sys

STATUS = {"start": 1, "stop": 2, "interim": 3}


def attr(t: int, v: bytes) -> bytes:
    return bytes([t, len(v) + 2]) + v


def main() -> int:
    if len(sys.argv) < 6:
        print(__doc__, file=sys.stderr)
        return 2
    host, _, port = sys.argv[1].rpartition(":")
    secret = sys.argv[2].encode()
    kind, user, sid = sys.argv[3], sys.argv[4], sys.argv[5]
    cls = sys.argv[6] if len(sys.argv) > 6 else ""
    seconds = int(sys.argv[7]) if len(sys.argv) > 7 else 0
    octets_in = int(sys.argv[8]) if len(sys.argv) > 8 else 0
    octets_out = int(sys.argv[9]) if len(sys.argv) > 9 else 0

    attrs = attr(40, struct.pack(">I", STATUS[kind]))  # Acct-Status-Type
    attrs += attr(1, user.encode())  # User-Name
    attrs += attr(32, b"ap-01")  # NAS-Identifier
    attrs += attr(4, socket.inet_aton("192.0.2.10"))  # NAS-IP-Address
    attrs += attr(30, b"00-11-22-33-44-55:ssid1")  # Called-Station-Id
    attrs += attr(31, b"02-00-00-00-00-01")  # Calling-Station-Id
    attrs += attr(44, sid.encode())  # Acct-Session-Id
    if cls:
        attrs += attr(25, cls.encode())  # Class
    if os.environ.get("ACCT_CUI"):
        attrs += attr(89, os.environ["ACCT_CUI"].encode())  # Chargeable-User-Identity
    if os.environ.get("ACCT_OPERATOR_NAME"):
        attrs += attr(126, os.environ["ACCT_OPERATOR_NAME"].encode())  # Operator-Name
    if kind != "start":
        attrs += attr(46, struct.pack(">I", seconds))  # Acct-Session-Time
        attrs += attr(42, struct.pack(">I", octets_in))  # Acct-Input-Octets
        attrs += attr(43, struct.pack(">I", octets_out))  # Acct-Output-Octets

    ident = os.urandom(1)[0]
    length = 20 + len(attrs)
    head = struct.pack(">BBH", 4, ident, length)
    # Accounting-Request の Request Authenticator（RFC 2866 §3）
    auth = hashlib.md5(head + bytes(16) + attrs + secret).digest()
    packet = head + auth + attrs

    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.settimeout(5)
        s.sendto(packet, (host, int(port)))
        try:
            data, _ = s.recvfrom(4096)
        except TimeoutError:
            print("応答なし")
            return 1
    if len(data) < 20 or data[0] != 5 or data[1] != ident:
        print(f"想定外の応答: code={data[0]} id={data[1]}")
        return 1
    want = hashlib.md5(data[:4] + auth + data[20:] + secret).digest()
    if data[4:20] != want:
        print("Response Authenticator が合わない")
        return 1
    print("Accounting-Response")
    return 0


if __name__ == "__main__":
    sys.exit(main())
