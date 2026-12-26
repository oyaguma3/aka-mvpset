#!/bin/bash
# ログインの内蔵（aka-ossbss の顧客の入口）の検証機の通しの台本。手元で動かす。検証機（simwifi）の compose は login.sh を ssh で呼び、
# 画面は playwright-cli で開く（運用の入口は Cloudflare Access、顧客の入口は aka-ossbss のログイン）。確認事項 V1〜V10。
#
#   WORK=<手元の作業ディレクトリ> ./drive.sh <段> [引数]
#
# $WORK/site.env（公開しない）: OPS（運用の入口の URL）、CUST（顧客の入口の URL）、ADMIN_EMAIL、OSSBSS_ACCESS_TEAM_DOMAIN、OSSBSS_ACCESS_AUD、
# HOME_IP（手元の回線の公開のアドレス）。LOCAL=1 なら、手元で動かした aka-ossbss（開発用の設定。LOCAL_LOG・LOCAL_DB）を相手に台本だけを試す。
# VPS=1 なら、検証環境の VPS の管理面（配置済みの aka-ossbss。/opt/aka-ossbss）を相手にする: 補助は login-vps.sh（SQL・ログ・curl・監査ログを読むだけ）で、
# compose の用意・起動・片付け（DB を消す）はしない。顧客の入口は、運用ガイド 15.1 の手順で先に開いておく。TENANT に既にあるテナントの名前を渡す。
# PW_CONFIG で playwright-cli の設定を差し替えられる（手元のリゾルバーが顧客のホスト名の「名前なし」を覚えている間、Chrome に
# --host-resolver-rules で接続先を教える、など）。
# 段は README の表。結果は $WORK/results.tsv（時刻・項目・PASS/FAIL/INFO・内容）、画面の台本の出力は $WORK/out/（600。トークンを含む）。
set -uo pipefail
T=$(cd "$(dirname "$0")" && pwd)
: "${WORK:?}"
. "$WORK/site.env"
mkdir -p "$WORK/out" "$WORK/run"
chmod 700 "$WORK" "$WORK/out"
RES=$WORK/results.tsv
REMOTE='~/aka-work/login'
LOCAL=${LOCAL:-}
VPS=${VPS:-}
VPS_HOST=${VPS_HOST:-aka-mgmt}
VPS_SSH() { ssh -o ConnectTimeout=15 -F "${AKA_SSH_CONFIG:-$HOME/aka-deploy/ssh_config}" "$VPS_HOST" "$@"; }
TENANT=${TENANT:-lg-t1}
# 利用者（顧客の入口）。A はパスワード＋確認コード、B はパスキー、R は実物の端末の試し（V6）
EA=lg-a@example.com EB=lg-b@example.com ER=lg-real@example.com

mark() { # <項目> <内容> <0 なら PASS>
	local r=FAIL
	[ "$3" = 0 ] && r=PASS
	printf '%s\t%s\t%s\t%s\n' "$(date +%T)" "$1" "$r" "$2" | tee -a "$RES"
}
note() { printf '%s\t%s\tINFO\t%s\n' "$(date +%T)" "$1" "$2" | tee -a "$RES"; }
# 検証機の側の補助（LOCAL では手元の相当のもの）
L() {
	local q="" a
	for a in "$@"; do q="$q $(printf '%q' "$a")"; done
	if [ -n "$VPS" ]; then
		VPS_SSH "bash \$HOME/aka-login/login-vps.sh$q" < /dev/null
		return
	fi
	ssh -o ConnectTimeout=15 simwifi "cd $REMOTE/tools && ./login.sh$q" < /dev/null
}
sql() {
	if [ -n "$LOCAL" ]; then
		printf '%s\n' "$1" | docker exec -i ossbss-test-pg psql -U ossbss -d "${LOCAL_DB:-ossbss_lg}" -At -v ON_ERROR_STOP=1
	else
		L sql "$1"
	fi
}
applog() { if [ -n "$LOCAL" ]; then cat "$LOCAL_LOG"; else L logs aka-ossbss; fi; }
# PW <利用者> <playwright-cli の引数...>: 利用者ごとに別の playwright-cli のセッション（クッキーを分ける）
PW() {
	local s=$1
	shift
	(cd "$WORK" && timeout "${PWT:-600}" playwright-cli -s="lg-$s" "$@" < /dev/null)
}
open_browser() { # <利用者>
	PW "$1" list 2> /dev/null | grep -q "lg-$1" && return 0
	PW "$1" open --config="${PW_CONFIG:-$T/pw-config.json}" --idle-timeout 0 > /dev/null 2>&1
}
# UI <利用者> <台本> [引数...]: 台本に共通の部品と値を差し込んで動かし、結果の行を results.tsv に、out を $WORK/out/<台本>.json に書く
UI() {
	local who=$1 name=$2 f
	shift 2
	f="run-$name.js"
	open_browser "$who"
	python3 -I - "$T/ui/$name.js" "$T/ui/lib.js" "$WORK/$f" "$OPS" "$CUST" "$@" << 'PY'
import sys
src, lib, dst, ops, cust, *args = sys.argv[1:]
s = open(src, encoding="utf-8").read().replace("/*LIB*/", open(lib, encoding="utf-8").read())
s = s.replace("__OPS__", ops).replace("__CUST__", cust)
for i, a in enumerate(args, 1):
    s = s.replace(f"__A{i}__", a)
open(dst, "w", encoding="utf-8").write(s)
PY
	PW "$who" --raw run-code --filename="$f" 2>&1 | python3 -I -c '
import json, sys, time, os
res, outf, name = sys.argv[1:]
raw = sys.stdin.read()
js = [l for l in raw.splitlines() if l.startswith("\"")]
try:
    d = json.loads(json.loads(js[-1]))
except Exception:
    d = {"rows": [["U0", "FAIL", "台本 %s の失敗: %s" % (name, raw.strip()[:500].replace("\n", " "))]], "out": {}}
with open(res, "a", encoding="utf-8") as f:
    for r in d["rows"]:
        line = "\t".join([time.strftime("%H:%M:%S")] + [str(x).replace("\t", " ").replace("\n", " ") for x in r])
        print(line)
        f.write(line + "\n")
fd = os.open(outf, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
os.write(fd, json.dumps(d["out"], ensure_ascii=False).encode())
os.close(fd)
' "$RES" "$WORK/out/$name.json" "$name"
}
# out <台本> <JSON のパス（. 区切り）>: 台本の出力の値
out() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); [d := d[k] for k in sys.argv[2].split(".")]; print(d)' "$WORK/out/$1.json" "$2"; }
st() { python3 -I -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))))' "$WORK/out/st-$1.json"; } # 利用者の状態（パスワード・確認コードの秘密の値・最後の枠）
# save_st <利用者> <台本>: 台本の out.st があれば、その利用者の状態（st-<利用者>.json）を書き換える
save_st() { python3 -I -c 'import json,sys,os
d=json.load(open(sys.argv[1])).get("st")
if d:
    fd=os.open(sys.argv[2], os.O_WRONLY|os.O_CREAT|os.O_TRUNC, 0o600); os.write(fd, json.dumps(d).encode())' "$WORK/out/$2.json" "$WORK/out/st-$1.json"; }
# newpw: 新しいパスワードを作り、記録に出ないかを調べる値の一覧（out/passwords.txt）に足す
newpw() { python3 -I -c 'import secrets,os; p="Lg-"+secrets.token_urlsafe(15); fd=os.open(os.path.join(os.environ["WORK"],"out","passwords.txt"), os.O_WRONLY|os.O_CREAT|os.O_APPEND, 0o600); os.write(fd,(p+"\n").encode()); print(p)'; }
# ishome <値（カンマ区切り）>: どれも手元の回線（アドレスそのものか、試行を数える単位の /64）なら 0
ishome() { local v IFS=,; [ -n "$1" ] || return 1; for v in $1; do [ "$v" = "$HOME_IP" ] || [ "$v" = "${HOME_UNIT:-$HOME_IP}" ] || [ "$v" = "${HOME_IP4:-$HOME_IP}" ] || return 1; done; }
hn() { ishome "$1" && echo 手元の回線 || echo "$1"; }
aid() { sql "SELECT id FROM accounts WHERE email='$1'"; }
users_json() { printf '[{"key":"a","email":"%s","role":"tenant_user"},{"key":"b","email":"%s","role":"tenant_admin"},{"key":"r","email":"%s","role":"tenant_user"}]' "$EA" "$EB" "$ER"; }

. "$T/refs.env"
phase=${1:?段}
shift
case $phase in
setup) # 運用の入口でテナントと利用者 3 人を作り、招待のリンクを受け取る
	UI ops setup "$TENANT" "$(users_json)"
	;;
enroll-a) # A: パスワード＋確認コードで登録してログインし、クッキーの属性を見る
	pw=$(newpw)
	UI a enroll-pw "$(out setup links.a)" "$EA" "$pw"
	save_st a enroll-pw
	;;
enroll-b) # B: パスキーで登録してログインし、結び付き先を見る
	UI b enroll-pk "$(out setup links.b)" "$EB"
	;;
lock-user) # A: 利用者ごとの締め出し（10 分に 5 回）と、システム管理者の解除
	UI a logout > /dev/null
	UI a fail "[\"$EA\",\"$EA\",\"$EA\",\"$EA\",\"$EA\"]" 'wrong password 123' 700 > /dev/null
	n=$(sql "SELECT count(*) FROM login_locks WHERE unit='email' AND subject='$EA' AND released_at IS NULL AND until > now()")
	mark L1 "パスワードを 5 回誤ると利用者が締め出される（応答 $(out fail status)、締め出し $n）" "$([ "$n" = 1 ]; echo $?)"
	UI a login-check L2 "締め出しの間は、正しいパスワードでも入れない" fail pw "$(st a)"
	save_st a login-check
	UI ops unlock user "$(aid $EA)" tenant_user "$(out setup tenantId)" > /dev/null
	n=$(sql "SELECT count(*) FROM login_locks WHERE unit='email' AND subject='$EA' AND released_at IS NOT NULL AND released_by='$ADMIN_EMAIL'")
	mark L3 "システム管理者がアカウントの詳細から解除できる（ボタン $(out unlock shown)、応答 $(out unlock status)、解除の記録 $n）" "$([ "$(out unlock shown)" = True ] && [ "$n" -ge 1 ]; echo $?)"
	UI a login-check L4 "解除すると、正しいパスワードと確認コードで入れる" ok pw "$(st a)"
	save_st a login-check
	;;
lock-remote) # 接続元ごとの締め出し（10 分に 30 回）、その間もパスキーでは入れる、システム管理者の解除
	UI a logout > /dev/null
	UI b logout > /dev/null
	UI a fail "$(python3 -I -c 'import json; print(json.dumps(["lg-x%02d@example.com" % i for i in range(1, 31)]).replace(chr(34), chr(92) + chr(34)))')" 'wrong password 123' 700 > /dev/null
	subj=$(sql "SELECT subject FROM login_locks WHERE unit='remote' AND released_at IS NULL AND until > now() ORDER BY id DESC LIMIT 1")
	mark L5 "同じ接続元から 30 回誤ると接続元が締め出される（応答 $(out fail status)）" "$([ -n "$subj" ]; echo $?)"
	mark R2 "締め出しの接続元は手元の回線の公開のアドレス（Cf-Connecting-IP。IPv6 は /64。$(hn "$subj")）" "$(ishome "$subj"; echo $?)"
	UI a login-check L6 "接続元の締め出しの間は、正しいパスワードでも入れない" fail pw "$(st a)"
	save_st a login-check
	UI b login-check L7 "接続元の締め出しの間も、パスキーでは入れる" ok pk
	UI ops unlock remote "$subj" > /dev/null
	mark L8 "システム管理者のアカウントの一覧に締め出し中の接続元が出て、解除できる（一覧 $(out unlock subjects)、応答 $(out unlock status)）" "$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if sys.argv[2] in d.get("subjects", []) and d.get("status") in (200, 303) else 1)' "$WORK/out/unlock.json" "$subj"; echo $?)"
	UI a login-check L9 "解除すると、パスワードと確認コードで入れる" ok pw "$(st a)"
	save_st a login-check
	;;
role) # 入口と役割: 顧客の入口のセッションは運用担当に変わると消える、運用の入口はテナントの利用者を断って案内する（役割は SQL で付け替えて戻す）
	t=$(out setup tenantId)
	sql "UPDATE accounts SET role='operator', tenant_id=NULL WHERE email='$EA'" > /dev/null
	UI a expect-login E4 "運用担当に変わった利用者の顧客の入口のセッションは使えない" /me
	sql "UPDATE accounts SET role='tenant_user', tenant_id=$t WHERE email='$EA'" > /dev/null
	n=$(sql "SELECT count(*) FROM login_sessions WHERE account_id=$(aid $EA)")
	mark E5 "そのときセッションは DB から消える（残り $n）" "$([ "$n" = 0 ]; echo $?)"
	sql "UPDATE accounts SET role='tenant_user', tenant_id=$t WHERE email='$ADMIN_EMAIL'" > /dev/null
	UI ops ops-get H4 "運用の入口はテナントの利用者を 403 で断り、顧客の入口へ案内する" / 403 "${CUST}"
	sql "UPDATE accounts SET role='system_admin', tenant_id=NULL WHERE email='$ADMIN_EMAIL'" > /dev/null
	UI ops ops-get H5 "役割を戻すと運用の入口に入れる" / 200 "システム管理者"
	;;
me) # A: 自分の画面、再確認とトークンの入れ替え、前のトークンが使えない、ほかの端末のセッションの打ち切り
	UI a login-check M0 "A がログインする" ok pw "$(st a)"
	save_st a login-check
	sql "UPDATE login_sessions SET verified_at = now() - interval '11 minutes' WHERE account_id=$(aid $EA)" > /dev/null
	pw=$(newpw)
	UI a reauth "$(st a)" "$pw"
	save_st a reauth
	old=$(out reauth old)
	pre=; case $CUST in https:*) pre=__Host- ;; esac
	r=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H "Cookie: ${pre}ossbss_session=$old" "$CUST/me")
	mark M4 "再確認の前のトークンは使えない（$(echo "$r" | sed -E 's#https?://[^/ ]+##')）" "$(case $r in 30[0-9]*/login*) echo 0 ;; *) echo 1 ;; esac)"
	UI a2 login-check M5 "別の端末（別のブラウザー）からもログインする" ok pw "$(st a)"
	save_st a login-check
	UI a revoke M6
	UI a2 expect-login M7 "終えられた端末は、次の画面でログインの画面へ送られる" /me
	;;
prepare) # 検証機に作業場所・補助・値を置き、compose を置く（Tunnel のトークンは利用者が ~/aka-work/login-lab/tunnel-token に置いておく）
	if [ -n "$VPS" ]; then # VPS: 読むだけの補助を置く（compose には触れない）
		VPS_SSH 'mkdir -p ~/aka-login && cat > ~/aka-login/login-vps.sh && chmod 700 ~/aka-login/login-vps.sh' < "$T/login-vps.sh"
		L ps
		exit 0
	fi
	ssh simwifi "mkdir -p $REMOTE/tools $REMOTE/ossbss" < /dev/null
	git -C ~/projects/aka-ossbss archive "${OSSBSS_REF:?}" compose.yaml .env.example | ssh simwifi "tar x -C $REMOTE/ossbss"
	scp -q "$T/login.sh" simwifi:aka-work/login/tools/
	{ grep -E '^(CUST|ADMIN_EMAIL|OSSBSS_ACCESS_TEAM_DOMAIN|OSSBSS_ACCESS_AUD)=' "$WORK/site.env"; echo "OSSBSS_VERSION=${OSSBSS_REF:0:7}"; } | ssh simwifi "umask 077; cat > $REMOTE/site.env"
	ssh simwifi "docker pull -q curlimages/curl:8.11.1 > /dev/null" < /dev/null
	L setup
	;;
up) # compose を起動し、起動のログ（運用ガイド 2.3・15.1 の 4）を見る（VPS では起動せず、今のログを見るだけ）
	if [ -z "$VPS" ]; then
		L up
		sleep 5
	fi
	L logs aka-ossbss > "$WORK/run/startup.log"
	L logs cloudflared > "$WORK/run/cloudflared.log" 2>&1
	python3 -I - "$WORK/run/startup.log" "$CUST" << 'PY' | while IFS=$'\t' read -r id ok what; do mark "$id" "$what" "$ok"; done
import json, sys
log, cust = sys.argv[1:]
d = {}
for l in open(log, encoding="utf-8"):
    try:
        m = json.loads(l)
    except Exception:
        continue
    d.setdefault(m.get("msg"), []).append(m)
ce = (d.get("customer entrance") or [{}])[-1]
ph = (d.get("password hash") or [{}])[-1]
ls = [m.get("addr") for m in d.get("listening", [])]
print("O1\t%d\t起動のログの customer entrance の origin が顧客の入口（%s、待ち受け %s）" % (0 if ce.get("origin") == cust else 1, ce.get("origin") == cust, ",".join(ls)))
print("O2\t%d\t起動のログの password hash（%s、%s ms、level %s）" % (0 if ph.get("duration_ms") else 1, ph.get("argon2"), ph.get("duration_ms"), ph.get("level")))
PY
	n=$(grep -c 'Registered tunnel connection' "$WORK/run/cloudflared.log")
	mark O3 "cloudflared が Cloudflare に接続する（Registered tunnel connection $n 本）" "$([ "$n" -ge 1 ]; echo $?)"
	;;
login-start) # 運用の入口（Access）のログイン画面でメールアドレスを送る（PIN はユーザーから。10 分で切れる）
	open_browser ops
	PW ops goto "$OPS/" | grep -E 'Page Title'
	UI ops access-login "$ADMIN_EMAIL"
	;;
login-pin) # <PIN>
	UI ops access-pin "${1:?PIN}"
	;;
entrance) # 入口とホスト名（Cloudflare を通して。Access の口と内蔵のログインの口）
	r=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$OPS/")
	mark H1 "ログインしていない運用の入口の要求は Access のログインへ送られる（${r%% *} $(echo "${r#* }" | sed -E 's#^(https://[^/]*)/.*#\1/…#; s#[a-z0-9-]+\.cloudflareaccess\.com#<チーム>.cloudflareaccess.com#'))" "$(case $r in 30[0-9]*cloudflareaccess.com*) echo 0 ;; *) echo 1 ;; esac)"
	r=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$CUST/")
	mark H6 "顧客の入口には Access が付かず、aka-ossbss のログインの画面へ送られる（${r%% *} ${r#*$CUST}）" "$(case $r in 30[0-9]*"$CUST/login"*) echo 0 ;; *) echo 1 ;; esac)"
	r=$(curl -s -o /dev/null -w '%{http_code}' "$CUST/login")
	mark H7 "顧客の入口のログインの画面は誰でも開ける（$r）" "$([ "$r" = 200 ]; echo $?)"
	h=${CUST#https://}
	a=$(L curl -s -o /dev/null -w '%{http_code}' -H 'Host: other.example' http://aka-ossbss:8447/login)
	b=$(L curl -s -o /dev/null -w '%{http_code}' -H "Host: $h" http://aka-ossbss:8447/login)
	mark H8 "顧客の入口は OSSBSS_LOGIN_ORIGIN のホスト名の要求だけを受ける（別のホスト名 $a、そのホスト名 $b。compose のネットワークの中から）" "$([ "$a" = 421 ] && [ "$b" = 200 ]; echo $?)"
	c=$(L curl -s -o /dev/null -w '%{http_code}' http://aka-ossbss:8446/)
	mark H9 "運用の入口の口は Access の JWT がなければ断る（compose のネットワークの中から $c）" "$([ "$c" = 401 ]; echo $?)"
	;;
guard) # 守り: 別の出どころの POST、守りのヘッダー、使えない招待、Cf-Connecting-IP を偽れない
	r=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Origin: https://evil.example' -H 'Sec-Fetch-Site: cross-site' --data-urlencode 'email=lg-x99@example.com' --data-urlencode 'password=wrong password 123' "$CUST/login")
	mark G1 "別の出どころからのフォームの POST は断る（$r）" "$([ "$r" = 403 ]; echo $?)"
	curl -s -D "$WORK/run/headers.txt" -o /dev/null "$CUST/login"
	tr -d '\r' < "$WORK/run/headers.txt" | grep -iE '^(content-security-policy|cache-control|x-content-type-options|referrer-policy|strict-transport-security|x-frame-options):' > "$WORK/run/headers-sec.txt"
	ok=1
	grep -qi "^content-security-policy:.*frame-ancestors 'none'" "$WORK/run/headers-sec.txt" && grep -qi "^content-security-policy:.*form-action 'self'" "$WORK/run/headers-sec.txt" && grep -qi '^cache-control:.*no-store' "$WORK/run/headers-sec.txt" && ok=0
	mark G2 "ログインの画面の守りのヘッダー（$(cut -d: -f1 "$WORK/run/headers-sec.txt" | tr '\n' ' ')。CSP は frame-ancestors 'none'・form-action 'self' を含み、no-store）" $ok
	t=$(curl -s "$CUST/invite?t=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" | grep -c 'この招待は使えません')
	mark G3 "使えない招待のリンクは同じ文で断る（$t）" "$([ "$t" -ge 1 ]; echo $?)"
	b=$(curl -s -X POST -H "Origin: $CUST" -H 'Cf-Connecting-IP: 192.0.2.7' --data-urlencode 'email=lg-forge@example.com' --data-urlencode 'password=wrong password 123' -w ' %{http_code}' "$CUST/login" | tr -d '\n')
	if [ -n "$LOCAL" ]; then note G4 "手元では Cloudflare を通らない（$b）"; else mark G4 "要求に Cf-Connecting-IP を書くと Cloudflare が断る（${b##* } ${b% *}）" "$(case $b in *'error code: 1000'*) echo 0 ;; *) echo 1 ;; esac)"; fi
	r=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "Origin: $CUST" -H 'X-Forwarded-For: 192.0.2.7' -H 'True-Client-IP: 192.0.2.7' -H 'X-Real-IP: 192.0.2.7' --data-urlencode 'email=lg-forge2@example.com' --data-urlencode 'password=wrong password 123' "$CUST/login")
	rem=$(sql "SELECT string_agg(DISTINCT remote, ',') FROM login_attempts WHERE email='lg-forge2@example.com'")
	mark G5 "X-Forwarded-For などを書いても、記録の接続元は手元の回線のアドレスのまま（応答 $r、記録 $(hn "$rem")）" "$(ishome "$rem"; echo $?)"
	;;
ratelimit) # Cloudflare のレート制限（10 秒に 20 回を超えるとブロック、10 秒）
	seq 1 40 | xargs -P 20 -I{} curl -s -o /dev/null -w '%{http_code}\n' "$CUST/login" | sort | uniq -c | tr '\n' ' ' > "$WORK/run/ratelimit.txt"
	n=$(grep -oE '[0-9]+ 429' "$WORK/run/ratelimit.txt" | cut -d' ' -f1)
	mark C1 "ログインの口に 10 秒で 40 回送ると Cloudflare が 429 でブロックする（$(cat "$WORK/run/ratelimit.txt")）" "$([ "${n:-0}" -ge 1 ]; echo $?)"
	sleep 15
	r=$(curl -s -o /dev/null -w '%{http_code}' "$CUST/login")
	mark C2 "ブロックの時間が過ぎると開ける（15 秒後 $r）" "$([ "$r" = 200 ]; echo $?)"
	r=$(seq 1 40 | xargs -P 20 -I{} curl -s -o /dev/null -w '%{http_code}\n' "$CUST/static/app.css" | sort | uniq -c | tr '\n' ' ')
	note C3 "ルールの外のパス（/static/app.css）に同じ数を送ったとき（$r）"
	;;
remote) # 接続元: 試行の表・監査ログ・アクセスログの接続元が手元の回線の公開のアドレス
	a=$(sql "SELECT string_agg(DISTINCT remote, ',') FROM login_attempts")
	b=$(sql "SELECT string_agg(DISTINCT remote, ',') FROM audit_log WHERE action LIKE 'login.%' OR action LIKE 'invite.%' OR action LIKE 'credential.%' OR action LIKE 'session.%'")
	c=$(sql "SELECT string_agg(DISTINCT remote, ',') FROM login_sessions")
	applog > "$WORK/run/app.log"
	d=$(python3 -I -c 'import json,sys
s=set()
for l in open(sys.argv[1], encoding="utf-8"):
    try: m=json.loads(l)
    except Exception: continue
    if m.get("msg")=="access" and m.get("path","").startswith(("/login","/invite","/enroll","/me","/logout")): s.add(m.get("remote"))
import ipaddress
def inner(x):  # compose のネットワークの中から直接送った要求（H8・H9。Cloudflare を通らない）
    try: return ipaddress.ip_address(x) in ipaddress.ip_network("172.16.0.0/12")
    except ValueError: return False
print(",".join(sorted(x for x in s if x and not inner(x))))
print(",".join(sorted(x for x in s if x and inner(x))), file=open(sys.argv[2], "w"))' "$WORK/run/app.log" "$WORK/run/inner.txt")
	mark R1 "試行の表・監査ログ・セッション・アクセスログの接続元は手元の回線の公開のアドレス（試行 $(hn "$a")、監査 $(hn "$b")、セッション $(hn "$c")、アクセス $(hn "$d")。compose のネットワークの中から直接送った分 $(cat "$WORK/run/inner.txt") は除く）" "$(ishome "$a" && ishome "$b" && ishome "$c" && ishome "$d"; echo $?)"
	;;
logs) # 記録: 監査ログの種類、パスワード・確認コードの秘密の値・招待とセッションのトークンがログに出ない
	sql "SELECT action || ' ' || coalesce(detail->>'method', '') || ' ' || count(*) FROM audit_log WHERE action ~ '^(login|invite|credential|session)\.' GROUP BY action, detail->>'method' ORDER BY 1" > "$WORK/run/audit-actions.txt"
	want="login.success login.lock login.unlock login.logout invite.create invite.use credential.password.set credential.password.change credential.passkey.add session.revoke"
	miss=""
	for w in $want; do grep -q "^$w " "$WORK/run/audit-actions.txt" || miss="$miss $w"; done
	m=$(grep -c '^login.success passkey ' "$WORK/run/audit-actions.txt")
	mark O4 "監査ログに顧客の入口の操作が残る（$(awk '{print $1}' "$WORK/run/audit-actions.txt" | sort -u | tr '\n' ' ')。足りない:${miss:- なし}、パスキーのログインの記録あり $m）" "$([ -z "$miss" ] && [ "$m" = 1 ]; echo $?)"
	applog > "$WORK/run/app.log"
	if [ -z "$LOCAL" ]; then
		L logs cloudflared > "$WORK/run/cloudflared.log" 2>&1
		L logs postgres > "$WORK/run/postgres.log" 2>&1
		L audit > "$WORK/run/audit.jsonl"
	else
		cat "$(dirname "$LOCAL_LOG")"/audit/*.jsonl > "$WORK/run/audit.jsonl" 2> /dev/null
		: > "$WORK/run/cloudflared.log"
		: > "$WORK/run/postgres.log"
	fi
	sql "COPY (SELECT row_to_json(a) FROM audit_log a) TO STDOUT" > "$WORK/run/audit-db.jsonl"
	python3 -I - "$WORK" << 'PY' | while IFS=$'\t' read -r id ok what; do mark "$id" "$what" "$ok"; done
import json, os, re, sys, glob
w = sys.argv[1]
secrets = {"パスワード": open(w + "/out/passwords.txt").read().split() if os.path.exists(w + "/out/passwords.txt") else []}
for f in glob.glob(w + "/out/st-*.json"):
    d = json.load(open(f))
    secrets["確認コードの秘密の値"] = secrets.get("確認コードの秘密の値", []) + [d.get("secret", "").replace(" ", "")]
for f in glob.glob(w + "/out/*.json"):
    s = open(f).read()
    secrets.setdefault("招待のトークン", []).extend(re.findall(r"invite\?t=([A-Za-z0-9_-]{20,})", s))
for name in ("enroll-pw", "reauth"):
    p = w + "/out/%s.json" % name
    if os.path.exists(p):
        d = json.load(open(p))
        secrets.setdefault("セッションのトークン", []).extend(v for v in (d.get("session"), d.get("old")) if v)
logs = {n: open(w + "/run/" + n, encoding="utf-8", errors="replace").read() for n in ("app.log", "cloudflared.log", "postgres.log", "audit.jsonl", "audit-db.jsonl")}
found = []
for kind, vals in secrets.items():
    for v in vals:
        if len(v) < 8:
            continue
        for n, t in logs.items():
            if v in t:
                found.append("%s が %s に" % (kind, n))
cnt = {k: len(set(v for v in vs if len(v) >= 8)) for k, vs in secrets.items()}
# 対照: 調べ方が効いていること（利用者のメールアドレスは記録に出る）
ctl = sum(t.count("lg-a@example.com") for t in logs.values())
print("O5\t%d\tパスワード・確認コードの秘密の値・招待とセッションのトークンが、aka-ossbss・cloudflared・PostgreSQL のログと監査ログ（ファイルと DB）に出ない（調べた値 %s。%s）" % (0 if not found and ctl > 0 else 1, "、".join("%s %d" % kv for kv in cnt.items()), "、".join(found) or "見つからない。対照のメールアドレスは %d 回出る" % ctl))
PY
	;;
real) # V6: 実物の端末で試す利用者（R）の招待のリンクを出す（報告に書く。24 時間・1 回限り）
	echo "R（$ER）の招待のリンク: $(out setup links.r)"
	;;
real-check) # V6 の後: R のパスキー（旗・カウンター・transports・AAGUID）と監査ログ
	sql "SELECT name, encode(aaguid, 'hex'), sign_count, flags, transports, attachment, created_at, last_used_at, clone_suspected_count FROM account_passkeys WHERE account_id=$(aid $ER) ORDER BY id"
	sql "SELECT time, action, detail FROM audit_log WHERE actor_email='$ER' OR target LIKE '%$ER%' ORDER BY id"
	;;
anon) # results.tsv を公開の形にする（ホスト名・アドレス・メールを伏せる）→ results/results.tsv
	mkdir -p "$T/results"
	python3 -I - "$RES" "$T/results/results.tsv" "$OPS" "$CUST" "$HOME_IP" "$ADMIN_EMAIL" "${HOME_IP4:-none}" "${HOME_UNIT:-none}" << 'PY'
import sys, re
src, dst, ops, cust, ip, admin, ip4, unit = sys.argv[1:]
s = open(src, encoding="utf-8").read()
for a, b in ((ops, "https://<運用のホスト名>"), (cust, "https://<顧客のホスト名>"), (ops.split("//")[1], "<運用のホスト名>"), (cust.split("//")[1], "<顧客のホスト名>"), (unit, "<手元の回線の /64>"), (ip, "<手元の回線>"), (ip4, "<手元の回線の IPv4>"), (admin, "<システム管理者>")):
    s = s.replace(a, b)
s = re.sub(r"[a-z0-9-]+\.cloudflareaccess\.com", "<チーム>.cloudflareaccess.com", s)
open(dst, "w", encoding="utf-8").write(s)
PY
	# 伏せ残しがないか（site.env の値と、チームのドメインで数える。0 なら伏せ残しなし）
	n=0
	for v in "${OPS#https://}" "${CUST#https://}" "$HOME_IP" "${HOME_IP4:-}" "${HOME_UNIT:-}" "$ADMIN_EMAIL" "${OSSBSS_ACCESS_TEAM_DOMAIN:-}" "${OSSBSS_ACCESS_AUD:-}"; do
		[ -n "$v" ] && n=$((n + $(grep -cF -- "$v" "$T/results/results.tsv")))
	done
	echo "伏せ残し $n"
	;;
clean) # 検証機の compose と作業場所を消す（VPS では、試験の利用者を画面から削除し、補助を消すだけ）
	if [ -n "$VPS" ]; then
		UI ops delete-users "$(printf '[{"key":"a","id":"%s"},{"key":"b","id":"%s"},{"key":"r","id":"%s"}]' "$(aid $EA)" "$(aid $EB)" "$(aid $ER)")"
		sql "SELECT 'accounts ' || count(*) FROM accounts WHERE email IN ('$EA','$EB','$ER'); SELECT 'locks ' || count(*) FROM login_locks; SELECT 'sessions ' || count(*) FROM login_sessions"
		VPS_SSH 'rm -rf ~/aka-login' < /dev/null
		# KEEP_OPS=1 なら、運用の入口のセッション（Access のログイン）は開いたままにする
		for s in ${KEEP_OPS:+} a a2 b; do PW "$s" close > /dev/null 2>&1; done
		[ -n "${KEEP_OPS:-}" ] || PW ops close > /dev/null 2>&1
		exit 0
	fi
	# 以下は検証機:（~/aka-work/ossbss-dev と ~/aka-work/login-lab の Tunnel のトークンは残す）。playwright-cli のセッションを閉じる
	L down || true
	ssh simwifi "sudo rm -rf ~/aka-work/login && docker image rm -f lgossbss-aka-ossbss:latest curlimages/curl:8.11.1 postgres:18.6 cloudflare/cloudflared:2026.10.3 > /dev/null; docker image prune -f > /dev/null; docker ps -aq | wc -l; docker images -q | wc -l; docker volume ls -q | wc -l; ls ~/aka-work" < /dev/null
	for s in ops a a2 b; do PW "$s" close > /dev/null 2>&1; done
	;;
*)
	echo "知らない段: $phase" >&2
	exit 2
	;;
esac
