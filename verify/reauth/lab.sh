#!/bin/bash
# 仮名認証と高速再認証の手元の通し。手元の Docker に aka-vecgen・aka-radius と、エッジの代わりの radsecproxy を 3 つ立てる
# （本物のエッジと同じイメージ。UDP で受けて刻印を付け、UDP で auth・acct へ）。エッジ a・b は同じテナント 42 の別のエッジ
# （フル認証と再認証が別のエッジを通る場面に使う）、エッジ t7 はテナント 7（刻印のテナントが変わる場面に使う）。
# エッジ c・d はテナント 42 で、AP が Chargeable-User-Identity（CUI）を求める形（c は CUI だけ、d は Operator-Name も付ける。cui.sh が使う）。
# 手元には sudo がないので、コンテナ（UID 65532）が読み書きするファイルは試しの間だけ 644・777 にする。
#
#   export WORK=<作業場所>（消してよい新しいディレクトリ）
#   verify/reauth/lab.sh up        # 立てる（イメージ aka-vecgen-aka-vecgen:latest と aka-radius:<RADIUS_IMAGE_TAG> は作っておく）
#   verify/reauth/lab.sh sub       # 試験の加入者 1 件を両側に登録する（IMSI=<15 桁> を渡すと、その加入者。run も同じ）
#   verify/reauth/lab.sh run <名前> [ポート] [ケース...]  # eapaka_test（$WORK/bin/eapaka_test）でケースを流す。既定は a のエッジと全ケース
#     CONFORMANCE_RULES='{ R-04: warn }' のように渡すと、eapaka_test の規則の扱いを上書きする（既知の違反を分けて見るとき）
#   verify/reauth/lab.sh recreate  # auth・acct・admin を今のイメージで作り直す
#   verify/reauth/lab.sh issue <none|pseudonym|reauth|both>  # 端末に渡す次の ID の設定を変えて、auth を作り直す
#   verify/reauth/lab.sh setenv <名前> [値]  # aka-radius の .env の値を変えて、auth・acct・admin を作り直す
#   verify/reauth/lab.sh rapi <メソッド> <パス> [本文]  # aka-radius の管理API を呼ぶ
#   verify/reauth/lab.sh valkey <コマンド...>  # aka-radius の Valkey にコマンドを送る
#   verify/reauth/lab.sh key <印>  # 仮名の鍵のファイルに新しい鍵を足す
#   verify/reauth/lab.sh hup       # auth に SIGHUP を送る
#   verify/reauth/lab.sh authlog <event_id の正規表現>  # auth のログの該当の行
#   verify/reauth/lab.sh logs      # aka-radius の event_id の数
#   verify/reauth/lab.sh backup <radius|vecgen> <出力のファイル>  # ノードの scripts/backup-valkey.sh で Valkey の写しを取る
#   verify/reauth/lab.sh restore <radius|vecgen> <写しのファイル> # ノードの scripts/restore-valkey.sh で Valkey を戻し、起動し直す
#   verify/reauth/lab.sh rc <引数...>・vc <引数...>  # aka-radius・aka-vecgen の compose（この検証環境のプロジェクト）をそのまま呼ぶ
#   verify/reauth/lab.sh down      # 片付ける
#   verify/reauth/lab.sh probe-check  # 立てて、外形監視と同じ認証（永続 ID のフル認証）が規則の違反なしで通ることを確かめる（束を作る CI が呼ぶ）
# RADIUS_SRC（既定は versions.env の RADIUS_REF の git archive）にディレクトリを渡すと、その作業ツリーの deployments/ を使う。
set -uo pipefail
T=$(cd "$(dirname "$0")" && pwd)
M=$(cd "$T/../.." && pwd)
WORK=${WORK:?作業場所}
# shellcheck source=../../versions.env
. "$M/versions.env"
V=$WORK/vecgen
R=$WORK/radius/deployments
P=$WORK/pki
RADIUS_IMAGE_TAG=${RADIUS_IMAGE_TAG:-${RADIUS_REF:0:7}}
# AKA_SRC は、aka-vecgen・aka-radius・eapaka_test のリポジトリを置いたディレクトリ（束を作る CI は、取り出した先を渡す）
AKA_SRC=${AKA_SRC:-$HOME/projects}
EAPAKA_TEST_SRC=${EAPAKA_TEST_SRC:-$AKA_SRC/eapaka_test}
# 加入者は IMSI で変えられる（規模と復旧の台本 scale.sh・recover.sh が、ほかの加入者の登録と認証に使う。鍵は同じ試験の値）
IMSI=${IMSI:-440109999200001}
KI=00112233445566778899aabbccddeeff
OPC=ffeeddccbbaa99887766554433221100
REALM=wlan.mnc010.mcc440.3gppnetwork.org
AP_SECRET=ap-secret-0123456789
export REAUTH_LAB=$T REAUTH_WORK=$WORK
vc() { (cd "$V" && docker compose -p reauthvecgen -f compose.yaml -f "$T/compose.vecgen.yaml" "$@"); }
rc() { (cd "$R" && docker compose -p reauthradius -f docker-compose.yml -f docker-compose.aka-av.yml -f "$T/compose.radius.yaml" "$@"); }
vapi() { curl -sS --cacert "$P/vecgen-admin.pem" --cert "$P/prov.pem" --key "$P/prov.key" -H X-Operator-Id:reauth -H Content-Type:application/json -X "$1" "https://localhost:9443/admin/v2$2" ${3:+-d "$3"} "${@:4}"; }
rapi() { curl -sS --cacert "$R/certs/admin/server.pem" --cert "$P/prov.pem" --key "$P/prov.key" -H X-Operator-Id:reauth -H Content-Type:application/json -X "$1" "https://localhost:9444/admin/v2$2" ${3:+-d "$3"} "${@:4}"; }
step() { echo "== $*"; }
edgeconf() { # <名前> <テナント> <共有シークレット> [書き換えに足す行]
	cat > "$WORK/edge-$1.conf" << EOF
# エッジの代わり（$1。テナント $2）。AP の役（eapaka_test）から UDP で受け、刻印（Vendor-Specific 32473/1）を付けて auth・acct へ UDP で送る
ListenUDP *:1812
ListenUDP *:1813
LogLevel 3
rewrite stamp {
    removeVendorAttribute 32473:1
    addVendorAttribute 32473:1:'$2
${4:+    $4}
}
client ap {
    type udp
    host 0.0.0.0/0
    secret $AP_SECRET
    rewriteIn stamp
}
server auth {
    type udp
    host auth
    port 1812
    secret $3
}
server acct {
    type udp
    host acct
    port 1813
    secret $3
}
realm * {
    server auth
    accountingServer acct
}
EOF
	chmod 644 "$WORK/edge-$1.conf"
}

case ${1:?段} in
up)
	mkdir -p "$WORK" "$P" "$WORK/run"
	step "リポジトリの中身"
	rm -rf "${WORK:?}/vecgen" "${WORK:?}/radius"
	mkdir -p "$V" "$WORK/radius"
	# リポジトリの一番上から取り出す（7 つを 1 つのリポジトリに取り込んだ形では、$AKA_SRC/<リポジトリ> がサブディレクトリになる。deploy/bin/build-images と同じ）
	git -C "$(git -C "$AKA_SRC/aka-vecgen" rev-parse --show-toplevel)" archive "$VECGEN_REF" | tar -x -C "$V"
	if [ -n "${RADIUS_SRC:-}" ]; then
		git -C "$RADIUS_SRC" ls-files -co --exclude-standard -z | (cd "$RADIUS_SRC" && tar --null -T - -c) | tar -x -C "$WORK/radius"
	else
		git -C "$(git -C "$AKA_SRC/aka-radius" rev-parse --show-toplevel)" archive "$RADIUS_REF" | tar -x -C "$WORK/radius"
	fi
	edgeconf a 42 reauth-edge-a-secret-0123456789
	edgeconf b 42 reauth-edge-b-secret-0123456789
	edgeconf t7 7 reauth-edge-t7-secret-0123456789
	# AP が CUI を求める形（RFC 4372: 値が NUL 1 オクテットの CUI を Access-Request に付ける）と、Operator-Name（RFC 5580）も付ける形。
	# eapaka_test は任意の属性を送れないので、エッジの代わりの書き換えで足す（Accounting は acct.py が自分で付ける）
	edgeconf c 42 reauth-edge-c-secret-0123456789 'addAttribute 89:%00'
	# radsecproxy は、数字で始まる値を数として扱う。文字列にするには先頭に ' を付ける（刻印の '42 と同じ）
	edgeconf d 42 reauth-edge-d-secret-0123456789 "addAttribute 89:%00
    addAttribute 126:'1example.net"

	step "管理のクライアントの証明書"
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 7 -subj /CN=provisioner -addext extendedKeyUsage=clientAuth -keyout "$P/prov.key" -out "$P/prov.pem" 2> /dev/null
	chmod 644 "$P"/*.pem "$P"/*.key

	step "aka-vecgen"
	cd "$V" || exit 1
	cp .env.example .env
	sed -i 's|^VALKEY_PASSWORD=.*|VALKEY_PASSWORD=reauth-vecgen-valkey|' .env
	echo "VECGEN_SHARED_NETWORK=reauth-av" >> .env
	mkdir -p secrets audit
	openssl rand -hex 32 > secrets/kek
	touch secrets/admin-clients
	fp=$(vc run --rm --no-deps -T aka-vecgen fingerprint < "$P/prov.pem" 2> /dev/null)
	echo "prov=$fp" > secrets/admin-clients
	: "${fp:?}"
	chmod 644 secrets/kek secrets/admin-clients
	chmod 777 audit
	vc up -d --no-build --wait --wait-timeout 120 || exit 1
	vc exec -T aka-vecgen /aka-vecgen admin-cert > "$P/vecgen-admin.pem"

	step "aka-radius"
	cd "$R" || exit 1
	cp .env.example .env
	sed -i 's|^VALKEY_PASSWORD=.*|VALKEY_PASSWORD=reauth-radius-valkey|' .env
	printf 'RADIUS_VERSION=%s\nAKA_SHARED_NETWORK=reauth-av\n' "$RADIUS_IMAGE_TAG" >> .env
	[ -n "${RADIUS_ENV_EXTRA:-}" ] && printf '%s\n' "$RADIUS_ENV_EXTRA" >> .env
	mkdir -p sources certs/admin secrets audit backups logs_on_host
	cp sources/sources.example.json sources/sources.json
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 7 -subj /CN=aka-radius -addext extendedKeyUsage=clientAuth \
		-keyout sources/vecgen-client.key -out sources/vecgen-client.pem 2> /dev/null
	VCLIENT=$(vc exec -T aka-vecgen /aka-vecgen client add -name aka-radius -cert - < sources/vecgen-client.pem)
	echo "$VCLIENT" | sed -n 's/^client \([0-9]*\) added.*/\1/p' > "$WORK/vecgen-client-id"
	vc exec -T aka-vecgen /aka-vecgen av-cert > sources/vecgen-av-server.pem
	touch secrets/admin-clients
	fp=$(rc run --rm --no-deps -T admin fingerprint < "$P/prov.pem" 2> /dev/null)
	echo "provisioner=$fp" > secrets/admin-clients
	chmod -R a+rX sources
	chmod 644 secrets/admin-clients
	chmod 777 audit backups logs_on_host certs/admin
	# 仮名の鍵（仮名に対応した版だけ。コマンドがなければ鍵なしで動かす）
	mkdir -p pseudonym
	if rc run --rm --no-deps -T auth pseudonym-key gen -indicator 1 > pseudonym/keys 2> /dev/null; then
		chmod 644 pseudonym/keys
	else
		rm -f pseudonym/keys
	fi
	# CUI の鍵（CUI に対応した版だけ。コマンドがなければ鍵なしで動かす）
	mkdir -p cui
	if rc run --rm --no-deps -T auth cui-key gen -indicator 1 > cui/keys 2> /dev/null; then
		chmod 644 cui/keys
	else
		rm -f cui/keys
	fi
	rc run --rm --no-deps -v ./certs/admin:/out admin admin-cert create -hosts aka-radius-admin,localhost,127.0.0.1 -out /out -operator reauth > /dev/null
	rc up -d --no-build --wait --wait-timeout 180 || exit 1
	echo "reauth-edge-a-secret-0123456789" | rc exec -T admin aka-radius client add -ip 172.30.252.41 -name edge-a -trust-stamp true -operator reauth
	echo "reauth-edge-b-secret-0123456789" | rc exec -T admin aka-radius client add -ip 172.30.252.42 -name edge-b -trust-stamp true -operator reauth
	echo "reauth-edge-t7-secret-0123456789" | rc exec -T admin aka-radius client add -ip 172.30.252.7 -name edge-t7 -trust-stamp true -operator reauth
	echo "reauth-edge-c-secret-0123456789" | rc exec -T admin aka-radius client add -ip 172.30.252.43 -name edge-c -trust-stamp true -operator reauth
	echo "reauth-edge-d-secret-0123456789" | rc exec -T admin aka-radius client add -ip 172.30.252.44 -name edge-d -trust-stamp true -operator reauth
	rc ps --format '{{.Service}} {{.Status}}'
	vc ps --format '{{.Service}} {{.Status}}'
	;;
sub)
	id=$(cat "$WORK/vecgen-client-id")
	step "加入者 $IMSI を aka-vecgen と aka-radius に登録する（テナント 42 と 7 のルール）"
	vapi POST /subscribers "{\"imsi\":\"$IMSI\",\"ki\":\"$KI\",\"opc\":\"$OPC\",\"sqnType\":\"inc32\",\"state\":\"active\",\"allowedClientIds\":[$id]}" -o /dev/null -w 'aka-vecgen %{http_code}\n'
	rules='{"tenantId":42,"nasId":"*","ssids":["*"]},{"tenantId":7,"nasId":"*","ssids":["*"]}'
	# ONE_TENANT=1 なら、テナント 42 のルールだけにする（加入者の今の回転の CUI は、ルールのテナントが 1 つのときだけ出る）
	[ -n "${ONE_TENANT:-}" ] && rules='{"tenantId":42,"nasId":"*","ssids":["*"]}'
	rapi POST /subscribers "{\"imsi\":\"$IMSI\",\"state\":\"active\",\"sourceId\":\"vecgen\",\"rules\":[$rules]}" -o /dev/null -w 'aka-radius %{http_code}\n'
	;;
run) # <名前> [ポート] [ケース...]
	name=${2:?名前}
	port=${3:-13812}
	shift 3 2> /dev/null || shift $#
	out=$WORK/run/$name
	mkdir -p "$out"
	cat > "$out/config.yaml" << EOF
radius:
  server_addr: "127.0.0.1:$port"
  secret: "$AP_SECRET"
  timeout_ms: 5000
  retries: 1
radius_attrs:
  nas_ip_address: "192.0.2.10"
  nas_identifier: "ap-01"
  called_station_id: "00-11-22-33-44-55:ssid1"
  calling_station_id: "02-00-00-00-00-01"
  eap_key_name: true
eap:
  method_mismatch_policy: "warn"
  permanent_id_policy: "always"
  aka_prime:
    net_name: "WLAN"
    net_name_check: "warn"
identity:
  realm: "$REALM"
sim:
  imsi: "$IMSI"
  ki: "$KI"
  opc: "$OPC"
  amf: "8000"
  sqn_initial_hex: "000000000000"
sqn_store:
  mode: "file"
  path: "$WORK/run/sqn.json"
mppe:
  mapping: "rfc5216"
conformance:
  default_must: "fail"
  default_should: "warn"
  rules: ${CONFORMANCE_RULES:-{\}}
identity_store:
  mode: "file"
  path: "$WORK/run/ids.json"
EOF
	if [ $# -eq 0 ]; then
		d=$EAPAKA_TEST_SRC/testdata/interop/hostapd
		set -- "$d/pseudonym_issue.yaml" "$d/pseudonym_use.yaml" "$d/unknown_pseudonym_requests_permanent.yaml" \
			"$d/reauth_1_issue.yaml" "$d/reauth_2_use.yaml" "$d/reauth_3_chain_repeat.yaml" "$d/reauth_4_reuse_rejected.yaml" \
			"$d/reauth_5_counter_too_small.yaml" "$d/reauth_6_cross_method.yaml" "$EAPAKA_TEST_SRC/testdata/cases/perm_id_req_from_pseudonym.yaml"
	fi
	"$WORK/bin/eapaka_test" -c "$out/config.yaml" --report junit --report-file "$out/report.xml" run "$@" > "$out/stdout.log" 2> "$out/trace.log"
	code=$?
	grep -hE '^(PASS|FAIL|ERROR) ' "$out/trace.log" "$out/stdout.log" | sort -u
	echo "exit $code（$out）"
	;;
probe-check) # 外形監視（deploy/probe）と同じ形の認証が、今の aka-vecgen・aka-radius・eapaka_test の組み合わせで通るか
	# eapaka_test の規則は既定のまま（MUST の違反は失敗）。組み合わせがずれると、ここで落ちる（確認事項 PR2・MD8）
	"$0" up || exit 1
	"$0" sub || exit 1
	out=$("$0" run probe-check 13812 "$T/cases/full_aka.yaml" "$T/cases/full_aka_prime.yaml")
	echo "$out"
	if [ "$(echo "$out" | grep -c '^PASS ')" -ne 2 ] || ! echo "$out" | grep -q '^exit 0'; then
		echo "== 外形監視と同じ認証が通らない（eapaka_test の出力と aka-radius の event_id の数）"
		tail -n 40 "$WORK/run/probe-check/stdout.log" "$WORK/run/probe-check/trace.log"
		"$0" logs
		exit 1
	fi
	;;
recreate) # auth・acct・admin を今のイメージと .env で作り直す（Valkey と加入者は残る）
	rc up -d --no-build --force-recreate --wait --wait-timeout 120 auth acct admin || exit 1
	rc ps --format '{{.Service}} {{.Status}}' | grep -E '^(auth|acct|admin) '
	;;
issue) # <none|pseudonym|reauth|both>: 端末に渡す次の ID の設定を変えて、auth を作り直す
	sed -i '/^RADIUS_IDENTITY_ISSUE=/d' "$R/.env"
	echo "RADIUS_IDENTITY_ISSUE=${2:?設定}" >> "$R/.env"
	rc up -d --no-build --force-recreate --wait --wait-timeout 120 auth || exit 1
	rc logs --no-color auth 2> /dev/null | grep -o '"identity_issue":"[a-z]*"' | tail -1
	;;
setenv) # <名前> <値>: aka-radius の .env の値を変えて、auth・acct・admin を作り直す（値が空なら行を消す）
	sed -i "/^${2:?名前}=/d" "$R/.env"
	[ -n "${3:-}" ] && echo "$2=$3" >> "$R/.env"
	rc up -d --no-build --force-recreate --wait --wait-timeout 120 auth acct admin > /dev/null 2>&1 || exit 1
	;;
rapi) # <メソッド> <パス> [本文]: aka-radius の管理API を呼ぶ
	rapi "${2:?メソッド}" "${3:?パス}" "${4:-}"
	echo
	;;
valkey) # <コマンド...>: aka-radius の Valkey にコマンドを送る
	shift
	rc exec -T valkey valkey-cli --no-auth-warning -a reauth-radius-valkey "$@"
	;;
key) # <鍵の印>: 仮名の鍵のファイルに新しい鍵を足す（最後の行の鍵で発行する。効かせるには hup）
	rc exec -T auth aka-radius pseudonym-key gen -indicator "${2:?鍵の印}" >> "$R/pseudonym/keys" || exit 1
	rc exec -T auth aka-radius pseudonym-key check
	;;
hup) # auth に SIGHUP を送る（取得先の登録簿と仮名の鍵の読み直し）
	rc kill -s HUP auth
	;;
authlog) # <event_id の正規表現>: auth のログの該当の行
	rc logs --no-color auth 2> /dev/null | grep -E "\"event_id\":\"(${2:?event_id})\"" | sed 's/^auth-1  | //'
	;;
logs)
	for svc in auth acct; do
		echo "$svc: WARN・ERROR $(rc logs --no-color "$svc" 2> /dev/null | grep -cE '"level":"(WARN|ERROR)"')"
		rc logs --no-color "$svc" 2> /dev/null | grep -oE '"event_id":"[A-Z_]+"' | sort | uniq -c | sort -rn | head -20
	done
	;;
backup | restore) # <radius|vecgen> <ファイル>: ノードのバックアップと戻しの台本（scripts/backup-valkey.sh・restore-valkey.sh）を動かす
	# 台本は素の docker compose を呼ぶので、この検証環境のプロジェクトと重ね合わせを COMPOSE_PROJECT_NAME・COMPOSE_FILE で渡す
	# （渡さないと、ディレクトリの名前のプロジェクト（ほかの環境のボリューム）を見に行く）
	f=${3:?ファイル}
	case $f in /*) ;; *) f=$PWD/$f ;; esac
	case ${2:?radius か vecgen} in
	radius) dir=$R scripts=../scripts project=reauthradius files=docker-compose.yml:docker-compose.aka-av.yml:$T/compose.radius.yaml ;;
	vecgen) dir=$V scripts=scripts project=reauthvecgen files=compose.yaml:$T/compose.vecgen.yaml ;;
	*) echo "radius か vecgen" >&2 && exit 2 ;;
	esac
	(cd "$dir" && COMPOSE_PROJECT_NAME=$project COMPOSE_FILE=$files "$scripts/$1-valkey.sh" "$f") || exit 1
	if [ "$1" = restore ]; then
		# 戻しの台本はアプリと Valkey を止めたままにするので、起動し直す
		if [ "$2" = radius ]; then rc up -d --no-build --wait --wait-timeout 180 > /dev/null 2>&1 || exit 1; else vc up -d --no-build --wait --wait-timeout 120 > /dev/null 2>&1 || exit 1; fi
	fi
	;;
rc) # aka-radius の compose をそのまま呼ぶ（規模と復旧の台本が使う）
	shift
	rc "$@"
	;;
vc) # aka-vecgen の compose をそのまま呼ぶ
	shift
	vc "$@"
	;;
down)
	rc down -v 2>&1 | tail -1
	vc down -v 2>&1 | tail -1
	docker run --rm -v "$WORK:/w" busybox:1.37.0 sh -c 'rm -rf /w/vecgen /w/radius /w/pki' 2> /dev/null
	;;
*)
	echo "段は up・sub・run・probe-check・recreate・issue・setenv・rapi・valkey・key・hup・authlog・logs・backup・restore・rc・vc・down" >&2
	exit 2
	;;
esac
