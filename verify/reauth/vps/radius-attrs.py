#!/usr/bin/env python3
"""データ面の WireGuard の口を流れる RADIUS（エッジ → aka-radius、平文の UDP）を読み、
Chargeable-User-Identity（89）と Operator-Name（126）が要求と応答に付いているかを 1 行ずつ出す。

  sudo timeout 150 python3 -I radius-attrs.py [口の名前（既定 wg-svc）] [NAS-Identifier の頭（既定は全部）]

読むだけ（何も送らない）。User-Name と Calling-Station-Id は伏せる。共有シークレットは要らない（属性 89・126 は平文）。
"""
import socket
import struct
import sys
import time

IFACE = sys.argv[1] if len(sys.argv) > 1 else "wg-svc"
NAS = sys.argv[2] if len(sys.argv) > 2 else ""
CODES = {1: "Access-Request", 2: "Access-Accept", 3: "Access-Reject", 4: "Accounting-Request",
         5: "Accounting-Response", 11: "Access-Challenge"}
ACCT = {1: "Start", 2: "Stop", 3: "Interim", 7: "On", 8: "Off"}


def show(v):
    """値を、印字できる文字はそのまま、ほかは \\xNN で出す。"""
    return "".join(chr(b) if 0x21 <= b < 0x7f else "\\x%02x" % b for b in v)


def main():
    # ETH_P_ALL で開く（IPv4 だけの指定では、この機械から出ていくパケット＝応答が見えない）。
    s = socket.socket(socket.AF_PACKET, socket.SOCK_DGRAM, socket.htons(0x0003))
    s.bind((IFACE, 0))
    seen = {}  # (相手の IP, ポート, Identifier) → 要求を出したかどうか（NAS で絞ったときに応答を対にする）
    while True:
        pkt, addr = s.recvfrom(65535)
        if addr[1] != 0x0800:
            continue
        if len(pkt) < 28 or pkt[0] >> 4 != 4 or pkt[9] != 17:
            continue
        ihl = (pkt[0] & 15) * 4
        sport, dport = struct.unpack("!HH", pkt[ihl:ihl + 4])
        if not {sport, dport} & {1812, 1813}:
            continue
        r = pkt[ihl + 8:]
        if len(r) < 20:
            continue
        code, ident, length = r[0], r[1], struct.unpack("!H", r[2:4])[0]
        attrs, i = [], 20
        while i + 2 <= min(length, len(r)):
            t, l = r[i], r[i + 1]
            if l < 2:
                break
            attrs.append((t, r[i + 2:i + l]))
            i += l
        get = lambda t: [v for a, v in attrs if a == t]
        request = dport in (1812, 1813)
        key = (pkt[12:16] if request else pkt[16:20], sport if request else dport, ident)
        if request:
            nas = show(get(32)[0]) if get(32) else ""
            if NAS and not nas.startswith(NAS):
                continue
            seen[key] = nas
        else:
            if NAS and key not in seen:
                continue
            nas = seen.pop(key, "")
        out = [time.strftime("%H:%M:%S"), CODES.get(code, str(code))]
        if get(40):
            out.append(ACCT.get(struct.unpack("!I", get(40)[0])[0], "?"))
        out.append("nas=" + (nas or "-"))
        out.append("CUI=" + (",".join('"%s"' % show(v) for v in get(89)) or "なし"))
        out.append("Operator-Name=" + (",".join('"%s"' % show(v) for v in get(126)) or "なし"))
        if get(25):
            out.append("Class あり")
        if get(79):
            out.append("EAP %d オクテット" % sum(len(v) for v in get(79)))
        print(" ".join(out), flush=True)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
