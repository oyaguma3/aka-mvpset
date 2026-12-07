#!/usr/bin/env bash
# 配置のリハーサル（確認事項 D16）。検証機の 2 台目で、Debian 13 のコンテナを VPS の代わりにして deploy/ を通す。
#   rehearsal.sh all | up | boot | apply | logrotate | test | rollback | close | pull | move | monitor | teardown
# 置き場所: <W>/repo に aka-mvpset の deploy/ と verify/deploy-rehearsal/、作業は <W>/work（WORK で変えられる）。
# ホストの設定は変えない。WireGuard はコンテナの中の wireguard-go、nftables はコンテナの名前空間の中だけ。
# 結果は <作業>/results.tsv（番号、内容、PASS/FAIL）。
# コンテナ・ネットワーク・イメージの名前はどれも rh- で始める（検証機の 2 台目では本物の ops-pc が動いているので、同じ名前を使わない）。
set -uo pipefail

H=$(cd "$(dirname "$0")" && pwd)
R=$(cd "$H/../.." && pwd)
W=${WORK:-$(cd "$H/../../.." && pwd)/work}
mkdir -p "$W"
RES=$W/results.tsv
NODES="mon data mgmt edge-01 edge-02"
declare -A IP=([data]=172.30.0.10 [mgmt]=172.30.0.11 [mon]=172.30.0.12 [edge-01]=172.30.0.21 [edge-02]=172.30.0.22 [ap]=172.30.0.30 [slack]=172.30.0.40 [pc]=172.30.0.100 [pc2]=172.30.0.101)
declare -A K=([data]=1 [mgmt]=2 [mon]=3 [edge-01]=4 [edge-02]=5)
# Docker が公開するポートの代わり（ノードの中で DNAT し、別のネットワークの受け口のコンテナへ送る）
declare -A PUBL=([data]="udp:1812 udp:1813 tcp:9443 tcp:9444" [mgmt]="tcp:8449" [edge-01]="tcp:9447 tcp:20000" [edge-02]="tcp:9447 tcp:20000" [mon]="tcp:3000 tcp:9090 tcp:9093")
SSHCFG=$W/ssh_config

check() { # <番号> <内容> <0 なら PASS>
	local r=FAIL
	[ "$3" = 0 ] && r=PASS
	printf '%s\t%s\t%s\n' "$1" "$2" "$r" | tee -a "$RES"
}
expect_ok() { "${@:3}" > /dev/null 2>&1; check "$1" "$2" $?; }
expect_ng() { if "${@:3}" > /dev/null 2>&1; then check "$1" "$2" 1; else check "$1" "$2" 0; fi; }
ex() { docker exec "rh-$1" "${@:2}"; }
try() { ex "$1" python3 /usr/local/bin/svc.py try "$2" "$3" "$4"; } # <元> <tcp|udp> <宛先> <ポート>
rssh() { ssh -F "$SSHCFG" -o ConnectTimeout=8 "$@"; }
SSHCFG2=$W/new/ssh_config # 移した先の PC の役の作業ディレクトリ（move の段）
rssh2() { ssh -F "$SSHCFG2" -o ConnectTimeout=8 "$@"; }

up() {
	echo "== イメージ"
	docker build -q -f "$H/Dockerfile.node" -t rh-node:dev "$H" > /dev/null || exit 1
	docker build -q -t rh-ops-pc:dev "$R/deploy/ops-pc" > /dev/null || exit 1
	echo "== ネットワークとコンテナ"
	docker network create --subnet 172.30.0.0/24 rh-inet > /dev/null
	local n k
	for n in $NODES; do
		k=${K[$n]}
		docker network create --subnet "172.31.$k.0/24" "rh-int-$n" > /dev/null
		docker run -d --name "rh-$n" --hostname "aka-$n" --network rh-inet --ip "${IP[$n]}" \
			--cap-add NET_ADMIN --device /dev/net/tun --sysctl net.ipv4.ip_forward=1 rh-node:dev > /dev/null
		docker network connect --ip "172.31.$k.2" "rh-int-$n" "rh-$n"
		# shellcheck disable=SC2086
		docker run -d --name "rh-$n-svc" --network "rh-int-$n" --ip "172.31.$k.3" --entrypoint python3 rh-node:dev \
			/usr/local/bin/svc.py serve ${PUBL[$n]} > /dev/null
		dnat "$n"
	done
	docker run -d --name rh-ap --network rh-inet --ip "${IP[ap]}" rh-node:dev > /dev/null
	mkdir -p "$W/ops-pc/state" "$W/ops-pc/data"
	docker run -d --name rh-ops-pc --network rh-inet --ip "${IP[pc]}" --cap-add NET_ADMIN --device /dev/net/tun \
		-v "$W/ops-pc/state:/state" -v "$W/ops-pc/data:/data" rh-ops-pc:dev > /dev/null
	docker ps --format '{{.Names}} {{.Status}}' | grep -E '^rh-'
}

dnat() { # Docker の公開の代わりの DNAT（リハーサルだけ）。Docker と同じく prerouting で DNAT し、forward を通す
	local n=$1 side="172.31.${K[$1]}.3" tcp="" udp="" s
	for s in ${PUBL[$n]}; do
		case $s in tcp:*) tcp="$tcp${tcp:+, }${s#tcp:}" ;; udp:*) udp="$udp${udp:+, }${s#udp:}" ;; esac
	done
	{
		echo "table ip rhnat {"
		echo "  chain pre {"
		echo "    type nat hook prerouting priority dstnat;"
		[ -n "$tcp" ] && echo "    fib daddr type local tcp dport { $tcp } dnat to $side"
		[ -n "$udp" ] && echo "    fib daddr type local udp dport { $udp } dnat to $side"
		echo "  }"
		echo "  chain post {"
		echo "    type nat hook postrouting priority srcnat;"
		echo "    ip daddr $side masquerade"
		echo "  }"
		echo "}"
	} | docker exec -i "rh-$n" nft -f -
}

boot() {
	echo "== 鍵と inventory"
	mkdir -p "$W/keys"
	[ -s "$W/keys/admin" ] || ssh-keygen -q -t ed25519 -N '' -C aka-mvp-rehearsal -f "$W/keys/admin"
	sleep 2
	local pc_pub pull
	pc_pub=$(docker logs rh-ops-pc 2>&1 | grep '^WGOPS_PUB_pc=' | tail -1)
	pull=$(docker logs rh-ops-pc 2>&1 | grep '^PULL_SSH_KEY=' | tail -1)
	sed -e "s|^PUB_data=.*|PUB_data=${IP[data]}|" -e "s|^PUB_mgmt=.*|PUB_mgmt=${IP[mgmt]}|" -e "s|^PUB_mon=.*|PUB_mon=${IP[mon]}|" \
		-e "s|^PUB_edge_01=.*|PUB_edge_01=${IP[edge-01]}|" -e "s|^PUB_edge_02=.*|PUB_edge_02=${IP[edge-02]}|" \
		-e 's|^BOOTSTRAP_SSH_FROM=.*|BOOTSTRAP_SSH_FROM="172.30.0.1"|' \
		-e "s|^ADMIN_SSH_KEY=.*|ADMIN_SSH_KEY=\"$(cat "$W/keys/admin.pub")\"|" \
		-e "s|^#OPS_PC_PROXY=.*|OPS_PC_PROXY=\"docker exec -i rh-ops-pc nc -N %h %p\"|" \
		-e "s|^ADMIN_SSH_IDENTITY=.*|ADMIN_SSH_IDENTITY=$W/keys/admin|" \
		-e 's|^OSSBSS_URL=.*|OSSBSS_URL=http://fake-slack:8080/|' \
		"$R/deploy/inventory.env.example" > "$W/inventory.env"
	{
		echo "$pc_pub"
		echo "$pull"
	} >> "$W/inventory.env"
	echo "== bootstrap.sh（docker exec で root として。VPS では KAGOYA の鍵で SSH）"
	local n
	for n in $NODES; do
		docker exec -i -e AKA_NO_SYSTEMD=1 "rh-$n" bash -s -- "$n" "$(cat "$W/keys/admin.pub")" \
			< "$R/deploy/host/bootstrap.sh" > "$W/boot-$n.log" 2>&1
		check "B-$n" "bootstrap.sh が $n で終わる" $?
		grep -E '^WG(SVC|OPS)_PUB_' "$W/boot-$n.log" >> "$W/inventory.env"
	done
	expect_ok B-root "sshd が root を断る設定（PermitRootLogin no）" sh -c "docker exec rh-data sshd -T | grep -qx 'permitrootlogin no'"
	render
	cp "$W/out/ops-pc/"{wg-ops.conf,ssh_config,nodes.list} "$W/ops-pc/state/"
	docker restart rh-ops-pc > /dev/null
	{
		echo "Include $W/out/ssh_config"
		echo "Host *"
		echo "    StrictHostKeyChecking no"
		echo "    UserKnownHostsFile /dev/null"
		echo "    LogLevel ERROR"
	} > "$SSHCFG"
	expect_ok B-ssh "作業ユーザー aka で公開のアドレスに SSH で入れる（最初の導入の間）" rssh aka-data-pub true
}

render() {
	python3 "$R/deploy/bin/render" "$W/inventory.env" "$W/out" > "$W/render.log" 2>&1
	check "R-render" "描き出し" $?
}

push() { # <ノード> <段 ...>: 公開のアドレスで送る。nft の段の後は 60 秒の内に確かめる
	# PUSH_VIA=wg で wg-ops を通す。PUSH_CFG・PUSH_OUT で別の作業ディレクトリ（移した先の PC の役）から送る
	local n=$1 how=${PUSH_VIA:-pub} cfg=${PUSH_CFG:-$SSHCFG} out=${PUSH_OUT:-$W/out}
	shift
	local host="aka-$n-pub"
	[ "$how" = wg ] && host="aka-$n"
	AKA_NO_SYSTEMD=1 AKA_SSH=$host AKA_SSH_CONFIG=$cfg "$R/deploy/bin/push-host" "$out" "$n" "$@" > "$W/push-$n.log" 2>&1
	local r=$?
	if [ $r = 0 ] && [[ " $* " == *" nft "* ]] && [ "${NO_CONFIRM:-0}" != 1 ]; then
		ssh -F "$cfg" -o ConnectTimeout=8 "$host" sudo aka-nft-confirm >> "$W/push-$n.log" 2>&1
		r=$?
	fi
	return $r
}

apply() {
	local n
	for n in $NODES; do
		push "$n" files wg nft
		check "A-$n" "apply-host.sh（files wg nft）が $n で終わり、新しい SSH で確かめられる" $?
	done
	sleep 5
	# つなぎに行く側から流して、ハンドシェイクを起こす
	for n in data mgmt edge-01 edge-02; do ex "$n" ping -c1 -W2 10.82.0.1 > /dev/null 2>&1; done
	for n in mgmt edge-01 edge-02; do ex "$n" ping -c1 -W2 10.81.0.1 > /dev/null 2>&1; done
	for n in edge-01 edge-02; do ex "$n" ping -c1 -W2 10.81.0.2 > /dev/null 2>&1; done
	docker exec rh-ops-pc nc -z -w3 10.82.0.1 3000 > /dev/null 2>&1
	sleep 2
}

handshakes() { # <ノード> <インターフェース> <期待するピアの数>
	local c
	c=$(ex "$1" wg show "$2" latest-handshakes | awk '$2 > 0' | wc -l)
	[ "$c" = "$3" ]
}

test_net() {
	echo "== WireGuard"
	expect_ok W1 "データ面の wg-svc が管理面とエッジ 2 台の 3 つとハンドシェイクする" handshakes data wg-svc 3
	expect_ok W2 "管理面の wg-svc がデータ面とエッジ 2 台の 3 つとハンドシェイクする" handshakes mgmt wg-svc 3
	expect_ok W3 "監視ノードの wg-ops が 4 ノードと ops-pc の 5 つとハンドシェイクする" handshakes mon wg-ops 5
	expect_ng W4 "エッジどうしは wg-svc でつながらない（edge-01 → edge-02）" ex edge-01 ping -c1 -W2 10.81.0.12
	expect_ng W5 "監視ノードは中継しない（ops-pc → データ面の wg-ops）" docker exec rh-ops-pc nc -z -w3 10.82.0.2 22
	expect_ng W6 "監視ノードは中継しない（データ面 → エッジの wg-ops）" ex data ping -c1 -W2 10.82.0.11
	echo "== 公開ポート（DNAT の後の forward。表 inet aka の published）"
	expect_ok P1 "エッジ → データ面の RADIUS（UDP 1812）" try edge-01 udp 10.81.0.1 1812
	expect_ok P2 "エッジ → データ面の RADIUS（UDP 1813）" try edge-02 udp 10.81.0.1 1813
	expect_ng P3 "管理面 → データ面の RADIUS は断る" try mgmt udp 10.81.0.1 1812
	expect_ok P4 "管理面 → aka-vecgen の管理API（9443）" try mgmt tcp 10.81.0.1 9443
	expect_ok P5 "管理面 → aka-radius の管理API（9444）" try mgmt tcp 10.81.0.1 9444
	expect_ng P6 "エッジ → データ面の管理API は断る" try edge-01 tcp 10.81.0.1 9443
	expect_ng P7 "インターネット → データ面の RADIUS は断る" try ap udp "${IP[data]}" 1812
	expect_ok P8 "エッジ → 管理面の CRL の配布（8449）" try edge-01 tcp 10.81.0.2 8449
	expect_ng P9 "データ面 → 管理面の 8449 は断る" try data tcp 10.81.0.2 8449
	expect_ok P10 "管理面 → エッジの管理API（9447）" try mgmt tcp 10.81.0.11 9447
	expect_ng P11 "データ面 → エッジの管理API は断る" try data tcp 10.81.0.11 9447
	expect_ok P12 "インターネットの AP → エッジのテナントのポート（20000）" try ap tcp "${IP[edge-01]}" 20000
	expect_ng P13 "インターネット → エッジの管理API は断る" try ap tcp "${IP[edge-01]}" 9447
	expect_ok P14 "ops-pc → 監視の画面（3000）" docker exec rh-ops-pc nc -z -w3 10.82.0.1 3000
	expect_ng P15 "データ面 → 監視の画面は断る" try data tcp 10.82.0.1 3000
	echo "== ホストへの入力（input）"
	local n
	for n in data mon; do docker exec -d "rh-$n" python3 /usr/local/bin/svc.py serve tcp:9100; done
	sleep 1
	expect_ok I1 "監視ノード → データ面の node_exporter（9100、wg-ops）" try mon tcp 10.82.0.2 9100
	expect_ng I2 "インターネット → データ面の 9100 は断る" try ap tcp "${IP[data]}" 9100
	expect_ng I3 "インターネット → データ面の SSH は断る（最初の導入の間も、手元のアドレス以外）" docker exec rh-ap nc -z -w3 "${IP[data]}" 22
	expect_ng I4 "エッジ → データ面の SSH（wg-svc）は断る" docker exec rh-edge-01 nc -z -w3 10.81.0.1 22
	echo "== SSH（ops-pc と監視ノードを踏み台に）"
	expect_ok S1 "手元 → aka-data（ops-pc → 監視ノード → wg-ops）で aka として入れる" sh -c "[ \"\$(ssh -F '$SSHCFG' -o ConnectTimeout=8 aka-data id -un)\" = aka ]"
	expect_ok S2 "手元 → aka-edge-02 も同じ経路で入れる" rssh aka-edge-02 true
}

rollback() {
	echo "== nftables の戻し（確かめがなければ 60 秒で前の規則に戻る）"
	sed -i 's|^BOOTSTRAP_SSH_FROM=.*|BOOTSTRAP_SSH_FROM=""|' "$W/inventory.env"
	render
	NO_CONFIRM=1 push data files nft
	expect_ng N1 "確かめる前は、手元から公開のアドレスへの SSH が断られる" rssh aka-data-pub true
	sleep 65
	expect_ok N2 "確かめがないので 60 秒で前の規則に戻り、また入れる" rssh aka-data-pub true
}

close() {
	echo "== 最初の導入を閉じる（BOOTSTRAP_SSH_FROM を空にして、wg-ops を通して送る）"
	local n
	sed -i 's|^BOOTSTRAP_SSH_FROM=.*|BOOTSTRAP_SSH_FROM=""|' "$W/inventory.env"
	render
	for n in $NODES; do
		PUSH_VIA=wg push "$n" files nft
		check "C-$n" "$n に wg-ops を通して送り、確かめられる" $?
	done
	expect_ng C1 "閉じた後は、公開のアドレスへの SSH が断られる" rssh aka-data-pub true
	expect_ok C2 "閉じた後も、wg-ops を通して入れる" rssh aka-mgmt true
}

pull() {
	echo "== ログとバックアップの取得（pull と rrsync -ro）"
	local n
	for n in $NODES; do
		ex "$n" sh -c 'install -d -o root -g pull -m 750 /srv/aka-pull/logs/x /srv/aka-pull/backups/20261105 &&
			echo log > /srv/aka-pull/logs/x/app.log-20261104.gz && echo bk > /srv/aka-pull/backups/20261105/b.tgz &&
			chgrp -R pull /srv/aka-pull && chmod -R g+rX /srv/aka-pull'
	done
	expect_ok G1 "ops-pc の pull.sh が 5 ノードから取りに行ける" docker exec rh-ops-pc /usr/local/bin/pull.sh
	local miss=0
	for n in $NODES; do [ -s "$W/ops-pc/data/$n/logs/x/app.log-20261104.gz" ] && [ -s "$W/ops-pc/data/$n/backups/20261105/b.tgz" ] || miss=1; done
	check G2 "取ったものが ops-pc の data/<ノード>/ にある" $miss
	expect_ng G3 "pull は書けない（rrsync -ro）" docker exec rh-ops-pc sh -c 'rsync -e "ssh -F /state/ssh_config" /etc/hostname aka-data:./x'
	expect_ng G4 "pull はシェルを動かせない" docker exec rh-ops-pc sh -c '[ "$(ssh -F /state/ssh_config aka-data id -un)" = pull ]'
	expect_ok G5a "pull の踏み台の転送で各ノードの 22 番には届く" docker exec rh-ops-pc sh -c 'timeout 10 ssh -F /state/ssh_config -W 10.82.0.2:22 aka-mon < /dev/null | head -c3 | grep -q SSH'
	expect_ng G5 "pull の踏み台の転送は各ノードの 22 番だけ（9100 は断る）" docker exec rh-ops-pc sh -c 'printf x | timeout 10 ssh -F /state/ssh_config -W 10.82.0.2:9100 aka-mon | head -c1 | grep -q x'
}

fake_slack_py() { # <置くディレクトリ>: 受けた本文を received.jsonl に 1 行ずつ書く、偽の Slack の受け口
	cat > "$1/fake_slack.py" << 'EOF'
import http.server, json
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        with open("/fake/received.jsonl", "ab") as f:
            f.write(body.replace(b"\n", b" ") + b"\n")
        self.send_response(200); self.end_headers(); self.wfile.write(b"ok")
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"ok")
http.server.HTTPServer(("0.0.0.0", 8080), H).serve_forever()
EOF
}

wake() { # WireGuard を置き直した後、つなぎに行く側から流してハンドシェイクを起こす
	local n
	for n in data mgmt edge-01 edge-02; do ex "$n" ping -c1 -W2 10.82.0.1 > /dev/null 2>&1; done
	docker exec rh-ops-pc nc -z -w3 10.82.0.1 22 > /dev/null 2>&1
	docker exec rh-ops-pc2 nc -z -w3 10.82.0.1 22 > /dev/null 2>&1
	sleep 2
}

move() {
	echo "== ops-pc を別の PC へ移す（2 台目を足して確かめてから 1 台目を外す。docs/deployment.md §11.1、確認事項 OP1〜OP5）"
	local n st N=$W/new S=$W/slack
	mkdir -p "$W/ops-pc2/state" "$W/ops-pc2/data" "$N" "$S"
	: > "$S/received.jsonl"
	fake_slack_py "$S"
	docker run -d --name rh-slack --network rh-inet --ip "${IP[slack]}" -v "$S:/fake" --entrypoint python3 rh-node:dev /fake/fake_slack.py > /dev/null
	echo "-- 新しい PC の役: 2 台目の ops-pc（名前 pc2）と、新しい作業ユーザーの鍵"
	docker run -d --name rh-ops-pc2 --network rh-inet --ip "${IP[pc2]}" --cap-add NET_ADMIN --device /dev/net/tun -e OPS_PC_NAME=pc2 \
		-v "$W/ops-pc2/state:/state" -v "$W/ops-pc2/data:/data" rh-ops-pc:dev > /dev/null
	[ -s "$W/keys/admin2" ] || ssh-keygen -q -t ed25519 -N '' -C aka-mvp-rehearsal-new -f "$W/keys/admin2"
	sleep 2
	docker logs rh-ops-pc2 > "$W/ops-pc2.log" 2>&1
	expect_ok V1 "2 台目の ops-pc が自分の名前の行（WGOPS_PUB_pc2・PULL_SSH_KEY_pc2）を出す" sh -c "grep -q '^WGOPS_PUB_pc2=' '$W/ops-pc2.log' && grep -q '^PULL_SSH_KEY_pc2=' '$W/ops-pc2.log'"
	{
		echo 'OPS_PCS="pc pc2"'
		echo 'OPS_pc2=10.82.0.101'
		grep -E '^(WGOPS_PUB_pc2|PULL_SSH_KEY_pc2)=' "$W/ops-pc2.log"
		echo "ADMIN_SSH_KEY_2=\"$(cat "$W/keys/admin2.pub")\""
	} >> "$W/inventory.env"
	render
	echo "-- 足す（今の経路＝1 台目を通して配る。監視ノードは WireGuard と nftables も）"
	local ifx
	ifx=$(ex mon cat /sys/class/net/wg-ops/ifindex)
	for n in $NODES; do
		st="files"
		[ "$n" = mon ] && st="files wg nft"
		# shellcheck disable=SC2086
		PUSH_VIA=wg push "$n" $st
		check "V-add-$n" "$n に 2 台目を足した設定を、1 台目の経路で送れる" $?
	done
	cp "$W/out/ops-pc2/"{wg-ops.conf,ssh_config,nodes.list} "$W/ops-pc2/state/"
	docker restart rh-ops-pc2 > /dev/null
	sleep 5
	wake
	expect_ok V2 "足した後も、1 台目の経路で入れる（入口が途切れない）" rssh aka-data true
	expect_ok V2b "監視ノードは wg-ops を置き直していない（相手を足しただけ。インターフェースが同じ）" sh -c "[ \"\$(docker exec rh-mon cat /sys/class/net/wg-ops/ifindex)\" = '$ifx' ]"
	expect_ok V3 "監視ノードの wg-ops が 4 ノードと ops-pc 2 台の 6 つとハンドシェイクする" handshakes mon wg-ops 6
	echo "-- 新しい PC の役の作業ディレクトリ（inventory.env の写しに、自分の入り方と鍵を書く）"
	{
		cat "$W/inventory.env"
		echo 'OPS_PC_PROXY="docker exec -i rh-ops-pc2 nc -N %h %p"'
		echo "ADMIN_SSH_IDENTITY=$W/keys/admin2"
	} > "$N/inventory.env"
	python3 "$R/deploy/bin/render" "$N/inventory.env" "$N/out" > "$N/render.log" 2>&1
	check "R-render" "描き出し（新しい PC の役）" $?
	{
		echo "Include $N/out/ssh_config"
		echo "Host *"
		echo "    StrictHostKeyChecking no"
		echo "    UserKnownHostsFile /dev/null"
		echo "    LogLevel ERROR"
	} > "$SSHCFG2"
	# 新しい経路で、古い作業ユーザーの鍵を使う設定（外した後に断られることを見る）
	sed "s|$W/keys/admin2|$W/keys/admin|" "$N/out/ssh_config" > "$N/ssh_config.oldkey.inc"
	sed "s|$N/out/ssh_config|$N/ssh_config.oldkey.inc|" "$SSHCFG2" > "$N/ssh_config.oldkey"
	expect_ok V4 "新しい経路（2 台目の ops-pc → 監視ノード）と新しい作業ユーザーの鍵で aka-data に入れる" sh -c "[ \"\$(ssh -F '$SSHCFG2' -o ConnectTimeout=8 aka-data id -un)\" = aka ]"
	expect_ok V5 "新しい経路で aka-edge-02 にも入れ、sudo が使える" rssh2 aka-edge-02 sudo true
	expect_ok V6 "2 台目の ops-pc → 監視の画面（3000）" docker exec rh-ops-pc2 nc -z -w3 10.82.0.1 3000
	expect_ok V7 "2 台目の ops-pc の pull.sh が 5 ノードから取りに行ける" docker exec rh-ops-pc2 /usr/local/bin/pull.sh
	local miss=0
	for n in $NODES; do [ -s "$W/ops-pc2/data/$n/logs/x/app.log-20261104.gz" ] && [ -s "$W/ops-pc2/data/$n/backups/20261105/b.tgz" ] || miss=1; done
	check V8 "取ったものが 2 台目の data/<ノード>/ にある" $miss
	expect_ok V9 "1 台目の pull.sh も並んで動く" docker exec rh-ops-pc /usr/local/bin/pull.sh
	expect_ok V10 "（外す前）古い作業ユーザーの鍵でも新しい経路で入れる" ssh -F "$N/ssh_config.oldkey" -o ConnectTimeout=8 aka-data true
	docker exec rh-ops-pc cat /state/pull_ed25519 | docker exec -i rh-ops-pc2 sh -c 'umask 077; cat > /tmp/old_pull; sed "s|/state/pull_ed25519|/tmp/old_pull|" /state/ssh_config > /tmp/old_cfg'
	expect_ok V11 "（外す前）1 台目の pull の鍵で取れる" docker exec rh-ops-pc2 sh -c 'rm -rf /tmp/o && mkdir /tmp/o && rsync -a -e "ssh -F /tmp/old_cfg" aka-data:./ /tmp/o/'
	echo "-- 取得の失敗を Slack に知らせる（確認事項 OP5）"
	printf 'http://%s:8080/hook\n' "${IP[slack]}" > "$W/ops-pc2/state/slack-webhook"
	chmod 600 "$W/ops-pc2/state/slack-webhook"
	docker exec rh-ops-pc2 /usr/local/bin/pull.sh > /dev/null 2>&1
	expect_ok V12 "取得が成功したときは知らせない" sh -c "[ ! -s '$S/received.jsonl' ]"
	echo edge-99 >> "$W/ops-pc2/state/nodes.list"
	expect_ng V13 "取れないノードがあると pull.sh は失敗で終わる" docker exec rh-ops-pc2 /usr/local/bin/pull.sh
	sed -i '/^edge-99$/d' "$W/ops-pc2/state/nodes.list"
	expect_ok V14 "失敗したノードの名前が、ops-pc の名前つきで Slack の形で届く" grep -q 'ops-pc pc2.*edge-99' "$S/received.jsonl"
	docker exec rh-ops-pc2 /usr/local/bin/pull-watch.sh
	expect_ng V15a "取得が動いていれば、動いていない知らせは出ない" grep -q '動いていません' "$S/received.jsonl"
	docker exec -e PULL_STALE_SEC=-1 rh-ops-pc2 /usr/local/bin/pull-watch.sh
	expect_ok V15 "取得が動いていないと知らせる（しきい値を下げて確かめる）" grep -q '動いていません' "$S/received.jsonl"
	docker exec -e PULL_STALE_SEC=-1 rh-ops-pc2 /usr/local/bin/pull-watch.sh
	expect_ok V16 "動いていない知らせは 1 日に 1 回（続けて呼んでも 1 行）" sh -c "[ \"\$(grep -c '動いていません' '$S/received.jsonl')\" = 1 ]"
	echo "-- 1 台目を外す（新しい PC の役の作業ディレクトリから、新しい経路で配る。古い作業ユーザーの鍵も外す）"
	sed -i '/^ADMIN_SSH_KEY_2=/d' "$N/inventory.env"
	{
		echo 'OPS_PCS="pc2"'
		echo "ADMIN_SSH_KEY=\"$(cat "$W/keys/admin2.pub")\""
	} >> "$N/inventory.env"
	python3 "$R/deploy/bin/render" "$N/inventory.env" "$N/out" > "$N/render.log" 2>&1
	check "R-render" "描き出し（1 台目を外した形）" $?
	for n in $NODES; do
		st="files"
		[ "$n" = mon ] && st="files wg nft"
		# shellcheck disable=SC2086
		PUSH_VIA=wg PUSH_CFG=$SSHCFG2 PUSH_OUT=$N/out push "$n" $st
		check "V-del-$n" "$n に 1 台目を外した設定を、新しい経路で送れる" $?
	done
	expect_ok V17 "外した後も、新しい経路で 5 ノードに入れる" sh -c "for n in $NODES; do ssh -F '$SSHCFG2' -o ConnectTimeout=8 aka-\$n true || exit 1; done"
	expect_ok V18 "監視ノードの wg-ops の相手は 5 つ（1 台目の鍵がない）" sh -c "[ \"\$(docker exec rh-mon wg show wg-ops peers | wc -l)\" = 5 ]"
	expect_ng V19 "外した後、1 台目の ops-pc は監視ノードに届かない" docker exec rh-ops-pc nc -z -w3 10.82.0.1 22
	expect_ng V20 "外した後、古い作業ユーザーの鍵では入れない" ssh -F "$N/ssh_config.oldkey" -o ConnectTimeout=8 aka-data true
	expect_ng V21 "外した後、1 台目の pull の鍵では取れない" docker exec rh-ops-pc2 sh -c 'rm -rf /tmp/o && mkdir /tmp/o && rsync -a -e "ssh -F /tmp/old_cfg" aka-data:./ /tmp/o/'
	expect_ok V22 "外した後も、2 台目の pull.sh が 5 ノードから取りに行ける" docker exec rh-ops-pc2 /usr/local/bin/pull.sh
	cp "$S/received.jsonl" "$W/slack-ops-pc.jsonl" 2> /dev/null
}

monitor() {
	echo "== 監視（設定の確かめと、警告から Slack の形の通知まで。ホストの Docker で動かす）"
	local M=$W/monitor
	rm -rf "$M"
	mkdir -p "$M/fake" "$M/textfile" "$M/secrets"
	cp -r "$R/deploy/monitor/." "$M/"
	cp "$W/out/mon/root/opt/aka-monitor/prometheus/prometheus.yml" "$M/prometheus/prometheus.yml.rendered"
	printf 'http://fake-slack:8080/hook\n' > "$M/secrets/slack-webhook"
	openssl rand -hex 16 > "$M/secrets/grafana-admin"
	chmod 644 "$M/secrets/"* # リハーサルだけ（VPS では apply-host.sh が UID ごとに 600）
	expect_ok M1 "描き出した prometheus.yml と rules.yml が promtool の検査を通る" docker run --rm -v "$M/prometheus:/etc/prometheus:ro" --entrypoint promtool prom/prometheus:v3.15.1 check config /etc/prometheus/prometheus.yml.rendered
	expect_ok M2 "alertmanager.yml が amtool の検査を通る" docker run --rm -v "$M/alertmanager:/a:ro" -v "$M/secrets:/run/secrets:ro" --entrypoint amtool prom/alertmanager:v0.34.2 check-config /a/alertmanager.yml
	# リハーサルの prometheus.yml: ホストの textfile を読む node_exporter だけを見る
	cat > "$M/prometheus/prometheus.yml" << 'EOF'
global: {scrape_interval: 15s, evaluation_interval: 15s}
rule_files: [/etc/prometheus/rules.yml]
alerting: {alertmanagers: [{static_configs: [{targets: [alertmanager:9093]}]}]}
scrape_configs:
  - job_name: node
    static_configs: [{targets: [node-exporter:9100], labels: {node: rehearsal}}]
EOF
	cat > "$M/compose.rehearsal.yaml" << EOF
services:
  node-exporter:
    image: prom/node-exporter:v1.12.1
    command: [--collector.disable-defaults, --collector.textfile, --collector.textfile.directory=/textfile]
    volumes: ["$M/textfile:/textfile:ro"]
  fake-slack:
    image: rh-node:dev
    entrypoint: ["python3", "/fake/fake_slack.py"]
    volumes: ["$M/fake:/fake"]
EOF
	fake_slack_py "$M/fake"
	printf 'MON_ADDR=127.0.0.1\n' > "$M/.env"
	(cd "$M" && docker compose -p rh-monitor -f compose.yaml -f compose.rehearsal.yaml up -d --wait > "$W/monitor-up.log" 2>&1)
	check M3 "監視の compose が起動し healthy になる" $?
	expect_ok M4 "Grafana が応え、ダッシュボード「aka-mvpset の概要」が置かれる" sh -c "curl -sf -u admin:\$(cat '$M/secrets/grafana-admin') 'http://127.0.0.1:3000/api/search?query=aka' | grep -q aka-overview"
	echo "== textfile.sh から警告まで"
	docker rm -f rh-alert-test > /dev/null 2>&1
	docker run -d --name rh-alert-test --restart unless-stopped busybox:1.37.0 sleep 1d > /dev/null
	AKA_TEXTFILE_DIR=$M/textfile bash "$R/deploy/node/textfile.sh"
	expect_ok M5 "textfile.sh がコンテナの状態を書く" grep -q 'aka_container_running{container="rh-alert-test"} 1' "$M/textfile/aka.prom"
	sleep 40
	expect_ok M6 "Prometheus が textfile の数値を読む" sh -c "curl -sf 'http://127.0.0.1:9090/api/v1/query?query=aka_container_running%7Bcontainer%3D%22rh-alert-test%22%7D' | grep -q '\"1\"'"
	docker stop rh-alert-test > /dev/null
	for _ in $(seq 18); do
		AKA_TEXTFILE_DIR=$M/textfile bash "$R/deploy/node/textfile.sh"
		grep -q ContainerNotRunning "$M/fake/received.jsonl" 2> /dev/null && break
		sleep 15
	done
	expect_ok M7 "止めたコンテナの警告が Slack の形で届く（ContainerNotRunning）" grep -q 'ContainerNotRunning.*rh-alert-test\|rh-alert-test.*ContainerNotRunning' "$M/fake/received.jsonl"
	cp "$M/fake/received.jsonl" "$W/slack-received.jsonl" 2> /dev/null
	docker rm -f rh-alert-test > /dev/null
}

logrot() { # 置いた logrotate の設定が、VPS と同じ権限のログのディレクトリで失敗しない（2026-12 に VPS で見つけた。LR1）
	# VPS では /opt/<リポジトリ> を git archive の tar で置くので、logs_on_host は作業ユーザーの持ち物で、グループが書ける（775）
	echo "== logrotate（データ面・管理面のログのディレクトリは aka の持ち物で 775）"
	local n d
	for n in data mgmt; do
		d=$(ex "$n" sed -n 's|^\(/[^ ]*\)/\*\.log .*|\1|p' /etc/logrotate.d/aka)
		ex "$n" sh -c "mkdir -p '$d' && chown aka:aka '$d' && chmod 775 '$d' && rm -f '$d'/app.log* && echo line > '$d/app.log'"
		expect_ok "L-$n-dry" "$n の logrotate の設定が、775 のディレクトリで誤りを出さない（dry-run）" \
			sh -c "[ -n '$d' ] && ! docker exec rh-$n logrotate -d -s /tmp/lr.state /etc/logrotate.d/aka 2>&1 | grep -q '^error:'"
		expect_ok "L-$n-run" "$n で logrotate が成功で終わり、ログが切り替わる（前のファイルができ、新しいファイルは空）" \
			docker exec "rh-$n" sh -c "logrotate -f -s /tmp/lr.state /etc/logrotate.d/aka && ls '$d'/app.log-* > /dev/null && [ -e '$d/app.log' ] && [ ! -s '$d/app.log' ]"
		# 確かめそのものの確かめ: su の行を外した設定は、同じディレクトリで断られる
		expect_ok "L-$n-neg" "$n で su の行を外した設定は「安全でない権限」で断られる（この確かめが効いている）" \
			sh -c "docker exec rh-$n sh -c \"grep -v '^[[:space:]]*su ' /etc/logrotate.d/aka > /tmp/lr-nosu; chmod 644 /tmp/lr-nosu; echo x > '$d/app.log'; logrotate -d -s /tmp/lr.state2 /tmp/lr-nosu 2>&1\" | grep -q 'insecure permissions'"
	done
}

teardown() {
	(cd "$W/monitor" 2> /dev/null && docker compose -p rh-monitor -f compose.yaml -f compose.rehearsal.yaml down -v > /dev/null 2>&1)
	local n
	for n in $NODES; do docker rm -f "rh-$n" "rh-$n-svc" > /dev/null 2>&1; docker network rm "rh-int-$n" > /dev/null 2>&1; done
	docker rm -f rh-ap rh-ops-pc rh-ops-pc2 rh-slack rh-alert-test > /dev/null 2>&1
	docker network rm rh-inet > /dev/null 2>&1
	docker ps -a --format '{{.Names}}' | grep -E '^rh-' || echo "コンテナとネットワークは片付けた"
}

case ${1:-} in
all)
	: > "$RES"
	up && boot && apply && logrot && test_net && rollback && close && pull && move && monitor
	echo "== 結果: PASS $(grep -c 'PASS$' "$RES") / $(wc -l < "$RES")"
	;;
up | boot | apply | close | pull | move | monitor | teardown | rollback) "$1" ;;
logrotate) logrot ;;
test) test_net ;;
*) echo "使い方: rehearsal.sh all|up|boot|apply|logrotate|test|rollback|close|pull|move|monitor|teardown" >&2; exit 2 ;;
esac
