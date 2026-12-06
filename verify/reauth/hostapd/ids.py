#!/usr/bin/env python3
"""hostapd のデバッグのログから、認証 1 回ごとの ID の流れを 1 行ずつ出す。

  python3 -I ids.py logs/hostapd.log [logs/marks.log] [--full] [--since HH:MM]

見るもの: EAP-Response/Identity、サーバーが求めた ID の種類（AT_ANY_ID_REQ など）と
端末の答え（AT_IDENTITY）、フル認証か高速再認証か、渡した次の仮名と再認証 ID、結果。
ID の種類は先頭の桁で決める（0・6 永続、2・7 仮名、4・8 再認証）。
永続 ID は既定で先頭 7 桁より後を伏せる（--full でそのまま出す）。
"""
import re
import sys
import time

TS = re.compile(r"^(\d+\.\d+): (.*)$")
SESS = re.compile(r"RADIUS SRV: \[(0x[0-9a-f]+) ([0-9a-fA-F.:]+)\] (.*)$")
REQ_SESS = re.compile(r"RADIUS SRV: Request for session (0x[0-9a-f]+)")
HEX = re.compile(r"^\s{4,}((?:[0-9a-f]{2} )+)\s+")

KIND = {"0": "永続", "6": "永続", "2": "仮名", "7": "仮名", "4": "再認証", "8": "再認証"}


def kind(ident):
    return KIND.get(ident[:1], "その他")


def show(ident, full):
    if not ident:
        return "(空)"
    user, _, realm = ident.partition("@")
    k = kind(user)
    if k == "永続" and not full:
        user = user[:7] + "…"
    elif k == "その他" and not full:
        user = user[:4] + "…" if len(user) > 4 else user
    r = ("@" + realm) if realm else ""
    return f"{k}[{user}{r}]"


class Session:
    def __init__(self, sid, ts, client):
        self.sid, self.ts, self.client = sid, ts, client
        self.sta = ""
        self.method = ""
        self.steps = []
        self.result = ""
        self.last_ident = None

    def add(self, s):
        if not self.steps or self.steps[-1] != s:
            self.steps.append(s)


def parse(path, full):
    sessions, order, cur = {}, [], None
    pending_sta = ""
    want_req = False     # "Generating Identity" の次の行
    hexbuf = None        # (ラベル, len, bytes)
    events = []          # 起動などの印

    def flush_hex():
        nonlocal hexbuf
        if hexbuf is None:
            return
        label, data = hexbuf
        hexbuf = None
        if cur is None:
            return
        ident = data.decode("ascii", "replace")
        if label == "at":
            if cur.last_ident != ident:
                cur.add("答え " + show(ident, full))
            cur.last_ident = ident

    with open(path, errors="replace") as f:
        for line in f:
            line = line.rstrip("\n")
            m = TS.match(line)
            if not m:
                h = HEX.match(line)
                if h and hexbuf is not None:
                    hexbuf[1].extend(bytes.fromhex(h.group(1).replace(" ", "")))
                continue
            flush_hex()
            ts, msg = float(m.group(1)), m.group(2)

            if want_req:
                want_req = False
                if cur is not None and msg.strip().startswith("AT_"):
                    cur.last_ident = None
                    cur.add("求め " + msg.strip())
                    continue
            if msg.startswith("RADIUS SRV: Calling-Station-Id: "):
                pending_sta = msg.split(": ", 2)[2]
                continue
            s = SESS.search(msg)
            if s:
                sid, client, rest = s.groups()
                if rest == "New session created":
                    cur = Session(sid, ts, client)
                    cur.sta, pending_sta = pending_sta, ""
                    sessions[(sid, ts)] = cur
                    order.append(cur)
                    continue
                cur = next((x for x in reversed(order) if x.sid == sid), cur)
                if cur is None:
                    continue
                if rest.startswith("EAP: EAP-Response/Identity '"):
                    cur.add("Identity " + show(rest.split("'", 1)[1].rsplit("'", 1)[0], full))
                elif rest.startswith("EAP: Propose EAP method"):
                    t = rest.rsplit("method=", 1)[1]
                    name = {"23": "AKA", "50": "AKA'"}.get(t, "type" + t)
                    if cur.method and cur.method != name:
                        cur.add(f"方式を {name} に")
                    cur.method = name
                elif rest == "Sending Access-Accept":
                    cur.result = "Accept"
                elif rest == "Sending Access-Reject":
                    cur.result = "Reject"
                continue
            r = REQ_SESS.search(msg)
            if r:
                cur = next((x for x in reversed(order) if x.sid == r.group(1)), cur)
                continue
            if cur is None:
                if "AP-ENABLED" in msg:
                    events.append((ts, "hostapd 起動"))
                continue
            if "AP-ENABLED" in msg:
                events.append((ts, "hostapd 起動"))
            elif msg == "EAP-AKA: Generating Identity":
                want_req = True
            elif msg.startswith("EAP-AKA: Identity - hexdump_ascii"):
                hexbuf = ("at", bytearray())
            elif msg == "EAP-AKA: Generating Challenge":
                cur.add("Challenge（フル認証）")
            elif msg == "EAP-AKA: Generating Re-authentication":
                cur.add("Reauthentication（高速再認証）")
            elif msg.strip().startswith("*AT_NEXT_PSEUDONYM"):
                cur.add("次の仮名を渡す")
            elif msg.strip().startswith("*AT_NEXT_REAUTH_ID"):
                cur.add("次の再認証 ID を渡す")
            elif msg.strip().startswith("*AT_COUNTER"):
                cur.add("counter " + msg.strip().split("(")[1].rstrip(")"))
            elif msg.startswith("EAP-AKA: Unknown reauth identity"):
                cur.add("知らない再認証 ID")
            elif msg.startswith("EAP-AKA: Unknown pseudonym"):
                cur.add("知らない仮名")
            elif msg.startswith("EAP-AKA: Unrecognized username"):
                cur.add("読めない ID")
            elif msg.startswith("EAP-AKA: Max fast re-authentication"):
                cur.add("再認証の回数の上限")
            elif msg == "EAP-AKA: Processing Synchronization-Failure":
                cur.add("再同期（AUTS）")
            elif msg.startswith("EAP-AKA: Client reported error"):
                cur.add("端末の誤り " + msg.rsplit(" ", 1)[1])
            elif msg.startswith("EAP-AKA: Client rejected authentication"):
                cur.add("端末が認証を拒否")
            elif msg.startswith("EAP-AKA: Challenge response includes the correct AT_MAC"):
                cur.add("応答の MAC 一致")
            elif msg.startswith("EAP-AKA: Re-authentication response includes the correct AT_MAC"):
                cur.add("応答の MAC 一致")
            elif msg.startswith("EAP-SIM: (encr) AT_COUNTER_TOO_SMALL"):
                cur.add("端末: AT_COUNTER_TOO_SMALL")
            elif msg.startswith("EAP-SIM: AT_RESULT_IND"):
                cur.add("端末: AT_RESULT_IND")
            elif "processNak" in msg or msg.startswith("EAP: EAP-Nak") or "EAP-Nak" in msg:
                cur.add("端末: Nak")
        flush_hex()
    return order, events


def marks(path):
    out = []
    try:
        with open(path, errors="replace") as f:
            for line in f:
                stamp, _, text = line.rstrip("\n").partition(" ")
                try:
                    t = time.mktime(time.strptime(stamp[:19], "%Y-%m-%dT%H:%M:%S"))
                except ValueError:
                    continue
                out.append((t, "== " + text))
    except FileNotFoundError:
        pass
    return out


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    full = "--full" in sys.argv
    since = None
    if "--since" in sys.argv:
        since = sys.argv[sys.argv.index("--since") + 1]
        args = [a for a in args if a != since]
    if not args:
        sys.exit(__doc__)
    order, events = parse(args[0], full)
    rows = []
    for s in order:
        sta = s.sta if full else (s.sta[-5:] if s.sta else "")
        text = " → ".join(s.steps + [s.result or "（結果なし）"])
        rows.append((s.ts, f"{s.sid:>5} sta={sta:<5} {s.method:<4} {text}"))
    if len(args) > 1:
        rows += marks(args[1])
    else:
        rows += [(t, "== " + e) for t, e in events]
    for t, text in sorted(rows, key=lambda r: r[0]):
        hm = time.strftime("%H:%M:%S", time.localtime(t))
        if since and time.strftime("%H:%M", time.localtime(t)) < since:
            continue
        print(hm, text)


if __name__ == "__main__":
    main()
