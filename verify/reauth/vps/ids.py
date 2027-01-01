#!/usr/bin/env python3
"""aka-radius の auth のログ（JSON の行）から、認証 1 回ごとの ID の流れを 1 行ずつ出す。

  python3 -I ids.py [--since [YYYY-MM-DDT]HH:MM[:SS]] [--imsi <IMSI か、その終わりの桁>] [--full] [--all] < auth.log

VPS では、データ面のログを流し込む（読むだけ）:

  ssh aka-data 'sudo tail -n 20000 /opt/aka-radius/deployments/logs_on_host/auth.log' | python3 -I ids.py --since 21:00

見るもの: EAP-Response/Identity の種類（永続・仮名・再認証）、サーバーが求め直した ID、仮名の受理と読めなかった理由、
高速再認証の始まり・成功・フル認証へ落とした理由、渡した次の仮名と再認証 ID、端末の誤り（AKA-Client-Error）、結果。
1 回の認証（EAP の会話）は trace_id でまとめる。IMSI は既定で先頭 6 桁と最後の 4 桁だけを出す（--full でそのまま）。
外形監視（NAS-Identifier が probe で始まる）は既定で出さない（--all で出す）。
--since は、時刻だけならログの日付によらず時刻で比べる（日付をまたぐと使えない）。日付つきなら日時で比べ、出力にも月日を付ける。
ログの time は日本時間（+09:00）。
"""
import datetime
import json
import sys

KIND = {"permanent": "永続", "pseudonym": "仮名", "reauth": "再認証"}
END = {"AUTH_SUCCESS": "フル認証 成功", "REAUTH_SUCCESS": "高速再認証 成功"}


def arg(name):
    """値つきの引数（--since 21:00 など）。なければ空。"""
    if name in sys.argv[1:-1]:
        return sys.argv[sys.argv.index(name) + 1]
    return ""


FULL = "--full" in sys.argv
ALL = "--all" in sys.argv
SINCE = arg("--since")
IMSI = arg("--imsi")


def imsi(v):
    v = str(v or "")
    if FULL or len(v) != 15:
        return v
    return v[:6] + "…" + v[-4:]


def ident(v):
    """Identity を出す。永続 ID（先頭が 0・6 で 15 桁が続く）は IMSI と同じ伏せ方にする。"""
    v = str(v or "")
    user, at, realm = v.partition("@")
    if not FULL and len(user) == 16 and user[0] in "06" and user[1:].isdigit():
        user = user[0] + imsi(user[1:])
    if not FULL and realm:
        realm = "…"
    return user + (at + realm if at else "")


def step(m):
    """1 行のログを、流れの中の短い語にする。出さない行は None。"""
    e = m.get("event_id", "")
    r = m.get("reason", "")
    if e == "EAP_IDENTITY_RECEIVED":
        # EAP-Response/Identity の行には値がない（種類は、続く「仮名を受理」「高速再認証」などの行の Identity で分かる）。
        # AKA-Identity（求め直した ID への答え）の行には値と種類がある
        if "identity" not in m:
            return "Identity"
        k = m.get("identity_type", "")
        return "答え[%s] %s" % (KIND.get(k, k or "?"), ident(m.get("identity")))
    if e == "EAP_PERMANENT_ID_REQUESTED":
        return "→永続 ID を求めた"
    if e == "EAP_FULLAUTH_ID_REQUESTED":
        return "→フル認証の ID を求めた"
    if e == "PSEUDONYM_ACCEPTED":
        return "仮名 %s を受理(印 %s)" % (ident(m.get("identity")), m.get("key_indicator", "?"))
    if e == "PSEUDONYM_UNREADABLE":
        return "仮名 %s を読めない(%s)" % (ident(m.get("identity")), r)
    if e == "REAUTH_STARTED":
        return "再認証 ID %s で高速再認証(counter %s)" % (ident(m.get("identity")), m.get("counter", "?"))
    if e == "REAUTH_FALLBACK":
        return "再認証 ID %s はフル認証へ(%s)" % (ident(m.get("identity")), r)
    if e == "REAUTH_FAILED":
        return "高速再認証 失敗(%s)" % r
    if e == "EAP_CHALLENGE_SENT":
        return "Challenge(type %s)" % m.get("eap_type", "?")
    if e in ("EAP_RESYNC_CHALLENGE", "EAP_RESYNC"):
        return "再同期"
    if e == "PSEUDONYM_ISSUED":
        return "次の仮名 %s(印 %s)" % (m.get("next_pseudonym", "?"), m.get("key_indicator", "?"))
    if e == "REAUTH_ISSUED":
        return "次の再認証 ID %s" % ident(m.get("next_reauth_id"))
    if e in ("PSEUDONYM_ISSUE_ERR", "REAUTH_ISSUE_ERR", "REAUTH_STORE_ERR"):
        return e
    if e == "EAP_IDENTITY_MISMATCH":
        # 結果ではなく知らせ（INFO）。EAP の Identity と RADIUS の User-Name が違う（判定には EAP の側を使う）
        return "(User-Name %s は EAP の Identity と違う)" % ident(m.get("user_name"))
    if e == "EAP_CLIENT_ERROR":
        return "端末の誤り(求めたもの %s、コード %s、Identity %s)" % (
            m.get("requested", "?"), m.get("error_code", "?"), ident(m.get("identity")))
    if e == "EAP_IDENTITY_ENCRYPTED":
        return "暗号化された Identity（拒否）"
    if e in END:
        # v1.6.0 から: Access-Accept で返した Chargeable-User-Identity（none は、AP が求めていないか、返す設定でない）
        cui = ""
        if m.get("cui_kind"):
            cui = " [CUI %s%s%s]" % (m["cui_kind"], " " + m["cui"] if m.get("cui") else "",
                                    " operator=" + m["operator_name"] if m.get("operator_name") else "")
        return "＝" + END[e] + cui
    if e.startswith(("AUTH_", "VECTOR_", "EAP_")):  # 拒否と誤り（上で扱わなかったもの）
        return "＝%s%s" % (e, "(%s)" % r if r else "")
    return None


def main():
    since = since_at = None
    if "T" in SINCE:
        since_at = datetime.datetime.fromisoformat(SINCE)
    elif SINCE:
        p = [int(x) for x in SINCE.split(":")] + [0, 0]
        since = p[0] * 3600 + p[1] * 60 + p[2]
    flows, order = {}, []
    for line in sys.stdin:
        line = line.strip()
        if not line.startswith("{"):
            line = line[line.find("{"):] if "{" in line else ""
        try:
            m = json.loads(line)
            if isinstance(m.get("log"), str) and m["log"].startswith("{"):
                m = json.loads(m["log"])
            t = datetime.datetime.fromisoformat(m["time"])
        except Exception:
            continue
        tr = m.get("trace_id")
        if not tr or m.get("app", "auth") != "auth":
            continue
        if since is not None and t.hour * 3600 + t.minute * 60 + t.second < since:
            continue
        if since_at is not None and t.replace(tzinfo=None) < since_at:
            continue
        f = flows.get(tr)
        if f is None:
            f = flows[tr] = {"t": t, "imsi": "", "nas": "", "tenant": "", "steps": []}
            order.append(tr)
        for k, src in (("imsi", "imsi"), ("nas", "nas_identifier"), ("tenant", "tenant_id")):
            if m.get(src) not in (None, "") and not f[k]:
                f[k] = str(m[src])
        s = step(m)
        if s:
            f["steps"].append(s)
    n = 0
    for tr in order:
        f = flows[tr]
        if not f["steps"]:
            continue
        if not ALL and f["nas"].startswith("probe"):
            continue
        if IMSI and not f["imsi"].endswith(IMSI):
            continue
        n += 1
        print("%s imsi=%s tenant=%s nas=%s | %s" % (
            f["t"].strftime("%m-%d %H:%M:%S" if since_at else "%H:%M:%S"), imsi(f["imsi"]) or "-", f["tenant"] or "-", f["nas"] or "-", " / ".join(f["steps"])))
    print("# %d 回" % n, file=sys.stderr)


if __name__ == "__main__":
    main()
