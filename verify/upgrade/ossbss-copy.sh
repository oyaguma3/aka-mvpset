#!/bin/bash
# aka-ossbss を新しい版に上げる前に、本番の DB の写しで上げ方を確かめる（v1.1.0 の確認事項 VT2、v1.2.0 の V2-3。結果は README）。
# 課金の締めの写しの台本（verify/scale/charging-copy.sh）と同じ形で、本番から切り離した一時の環境を管理面のノードの上に作る。
# 管理面のノードの上で、作業ユーザー（aka）が動かす。置き方: ssh … aka-mgmt 'cat > /var/tmp/aka-upg.sh && chmod 700 /var/tmp/aka-upg.sh' < ossbss-copy.sh
# 新しい版のイメージ（NEW。既定 aka-ossbss-new:latest）は先に docker load しておく。今の版（OLD）は本番のイメージ。
#   setup <メール>   本番の DB の写し（pg_dump）、一時の KEK、ダミーの証明書、専用のネットワーク、一時の postgres に戻す
#   compose          標準入力の新しい compose.yaml を、本番の .env で読めるか（docker compose config。値は出さない）
#   counts           写しの表の件数とスキーマの版
#   migrate          新しい版の `aka-ossbss migrate` で移行し、時間を測る（足された移行と、版ごとの表の様子を出す）
#   start <old|new> [login] [argon2]   一時の aka-ossbss を起動する（login を付けると顧客の入口を http://localhost で開く。
#                    AS=<メール> で、開発用の設定の利用者をそのアカウントにする）
#   account <メール> <役割> [テナント]   写しにアカウントを 1 件足す（移行の後。役割を見る画面の確かめ用）
#   stop             一時の aka-ossbss を止めて消す
#   pages            運用の入口の主な画面を GET して、状態と時間を出す（加入者のいちばん多いテナントの一括変更の画面を含む）
#   bulk <テナント> <active|inactive>   テナント全員の状態の一括変更を確かめの画面から投入し、ジョブの様子を出す
#                    （下流に届かないので、ジョブは接続の誤りで中断になる。対象の一覧を作る時間と中断を見る）
#   restore-sql      新しい restore-db.sh が足した行（ログインのセッションと途中の状態を空にする）を写しで流す
#   logs [行数]      一時の aka-ossbss のログ
#   clean            一時のコンテナ・ボリューム・ネットワーク・写し・KEK を消す
# 本番から切り離す: ネットワークは --internal、aka-provisioner の宛先は届かないアドレス、KEK は一時のもの、トンネルなし、
# ログは Fluent Bit に送らない。HTTP は busybox の wget を一時の aka-ossbss の名前空間で動かして送る。
set -euo pipefail
W=/var/tmp/aka-upg NET=aka-upg PG=aka-upg-pg OS=aka-upg-ossbss VOL=aka-upg-pgdata
OLD=aka-ossbss-aka-ossbss:latest NEW=${NEW:-aka-ossbss-new:latest}
WGET=prom/node-exporter:v1.12.1 URL=http://127.0.0.1:8446
psqlc() { docker exec -i $PG psql -U ossbss -d ossbss -At -F '|' -v ON_ERROR_STOP=1 "$@"; }
http() { docker run --rm -i --user 0:0 --network container:$OS --entrypoint wget $WGET -T 60 "$@"; }
ms() { echo $((($(date +%s%N) - $1) / 1000000)); }
img() { case $1 in old) echo $OLD ;; new) echo $NEW ;; *) echo "old か new" >&2; exit 2 ;; esac; }
cmd=${1:?段を指定する}
shift
case $cmd in
setup)
	email=${1:?管理者のメール}
	[ ! -e $W ] || { echo "$W がある（clean してから）" >&2; exit 1; }
	umask 077
	mkdir -p $W/certs
	t=$(date +%s%N)
	(cd /opt/aka-ossbss && docker compose exec -T postgres pg_dump -U ossbss -d ossbss -Fc) > $W/ossbss.dump
	echo "pg_dump: $(stat -c %s $W/ossbss.dump) バイト、$(ms $t) ms"
	docker run --rm --network none $OLD gen-kek > $W/kek
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 -subj /CN=aka-upg-dummy \
		-keyout $W/certs/key.pem -out $W/certs/cert.pem 2> /dev/null
	cat $W/certs/cert.pem $W/certs/key.pem > $W/certs/provisioner-client.pem
	mv $W/certs/cert.pem $W/certs/provisioner-server.pem
	rm $W/certs/key.pem
	pw=$(openssl rand -hex 24)
	printf 'POSTGRES_DB=ossbss\nPOSTGRES_USER=ossbss\nPOSTGRES_PASSWORD=%s\n' "$pw" > $W/pg.env
	cat > $W/os.env <<-EOF
		TZ=Asia/Tokyo
		OSSBSS_ADDR=127.0.0.1:8446
		OSSBSS_DB_ADDR=postgres:5432
		OSSBSS_DB_NAME=ossbss
		OSSBSS_DB_USER=ossbss
		OSSBSS_DB_PASSWORD=$pw
		OSSBSS_LOG_LEVEL=info
		OSSBSS_DEV_USER_EMAIL=$email
		OSSBSS_INITIAL_ADMIN_EMAIL=$email
		OSSBSS_PROVISIONER_URL=https://127.0.0.1:1/admin/v2
		OSSBSS_PROVISIONER_TIMEOUT=1s
		OSSBSS_PROVISIONER_CLIENT_CERT=/certs/provisioner-client.pem
		OSSBSS_PROVISIONER_SERVER_CERT=/certs/provisioner-server.pem
		OSSBSS_AUDIT_DIR=/data/audit
		OSSBSS_KEK_FILE=/run/secrets/kek
	EOF
	sudo chown -R 65532:65532 $W/kek $W/certs
	docker network create --internal $NET > /dev/null
	docker run -d --name $PG --network $NET --network-alias postgres --env-file $W/pg.env -v $VOL:/var/lib/postgresql postgres:18.6 > /dev/null
	until docker exec $PG pg_isready -h 127.0.0.1 -U ossbss -d ossbss -q; do sleep 1; done
	t=$(date +%s%N)
	docker exec -i $PG pg_restore -U ossbss -d ossbss --exit-on-error < $W/ossbss.dump
	echo "pg_restore: $(ms $t) ms"
	psqlc -c "SELECT pg_size_pretty(pg_database_size('ossbss'))"
	;;
compose)
	mkdir -p $W/compose
	cat > $W/compose/compose.yaml
	# 本番の .env（秘密の値を含む）で読めるかだけを見る。出力は捨てる
	if docker compose -f $W/compose/compose.yaml --env-file /opt/aka-ossbss/.env --project-directory /opt/aka-ossbss config -q; then
		echo "compose: 本番の .env で読める"
	else
		echo "compose: 読めない" >&2
		exit 1
	fi
	grep -o '^OSSBSS_LOGIN[A-Z_]*=' /opt/aka-ossbss/.env || echo "本番の .env に OSSBSS_LOGIN_* はない（顧客の入口は閉じたまま）"
	;;
counts)
	psqlc <<-'SQL'
		SELECT 'schema', coalesce(max(version), 0), count(*) FROM schema_migrations;
		SELECT 'tenants', count(*), count(*) FILTER (WHERE deleted_at IS NULL) FROM tenants;
		SELECT 'subscribers', count(*) FROM subscribers;
		SELECT 'accounts', count(*), string_agg(role, ',' ORDER BY id) FROM accounts;
		SELECT 'audit_log', count(*) FROM audit_log;
		SELECT 'charging_events', count(*) FROM charging_events;
		SELECT 'charging_files', count(*) FROM charging_files;
		SELECT 'usage_daily', count(*) FROM usage_daily;
		SELECT 'size', pg_size_pretty(pg_database_size('ossbss'));
	SQL
	;;
migrate)
	before=$(psqlc -c "SELECT coalesce(max(version), 0) FROM schema_migrations")
	t=$(date +%s%N)
	docker run --rm --network $NET --user 65532:65532 --env-file $W/os.env \
		-v $W/kek:/run/secrets/kek:ro -v $W/certs:/certs:ro --mount type=tmpfs,destination=/data,tmpfs-mode=1777 \
		$NEW migrate 2>&1 | tail -n 5
	echo "migrate: $(ms $t) ms（コンテナの起動を含む）"
	psqlc -c "SELECT version, name, applied_at FROM schema_migrations WHERE version > $before ORDER BY version"
	# 版ごとの表の様子（その表がある版だけ）
	psqlc <<-'SQL'
		SELECT to_regclass('login_sessions') IS NOT NULL AS login, to_regclass('bulk_job_changes') IS NOT NULL AS tenant_bulk \gset
		\if :login
		SELECT 'user_handle', count(*), count(user_handle), count(DISTINCT user_handle) FROM accounts;
		SELECT 'login_tables', (SELECT count(*) FROM login_sessions), (SELECT count(*) FROM login_flows), (SELECT count(*) FROM account_passkeys);
		\endif
		\if :tenant_bulk
		SELECT 'bulk_jobs', target, kind, state, count(*), count(tenant_id), min(created_role), max(created_role) FROM bulk_jobs GROUP BY 1, 2, 3, 4 ORDER BY 2, 3, 4;
		SELECT 'bulk_job_changes', count(*) FROM bulk_job_changes;
		\endif
	SQL
	;;
start)
	which=$(img "${1:?old か new}")
	extra=()
	if [ "${2:-}" = login ]; then
		extra=(-e OSSBSS_LOGIN_ORIGIN=http://localhost:8447 -e OSSBSS_LOGIN_ADDR=127.0.0.1:8447)
		[ -z "${3:-}" ] || extra+=(-e "OSSBSS_LOGIN_ARGON2=$3")
	fi
	[ -z "${AS:-}" ] || extra+=(-e "OSSBSS_DEV_USER_EMAIL=$AS")
	t=$(date +%s%N)
	docker run -d --name $OS --network $NET --user 65532:65532 --env-file $W/os.env "${extra[@]}" \
		-v $W/kek:/run/secrets/kek:ro -v $W/certs:/certs:ro --mount type=tmpfs,destination=/data,tmpfs-mode=1777 \
		--stop-timeout 40 "$which" serve > /dev/null
	for _ in $(seq 60); do
		[ "$(docker inspect -f '{{.State.Running}}' $OS)" = true ] || break
		http -q -O - $URL/healthz < /dev/null > /dev/null 2>&1 && break
		sleep 1
	done
	echo "$which${AS:+（$AS）}: $(docker inspect -f '{{.State.Status}} exit={{.State.ExitCode}}' $OS)、$(ms $t) ms"
	;;
stop)
	docker rm -f $OS > /dev/null 2>&1 || true
	;;
pages)
	imsi=$(psqlc -c "SELECT imsi FROM subscribers WHERE deleted_at IS NULL ORDER BY imsi LIMIT 1")
	tid=$(psqlc -c "SELECT tenant_id FROM subscribers WHERE imsi = '$imsi'")
	aid=$(psqlc -c "SELECT min(id) FROM accounts")
	big=$(psqlc -c "SELECT tenant_id FROM subscribers WHERE deleted_at IS NULL GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 1")
	for p in / /subscribers "/subscribers?tenant=$tid" "/subscribers/$imsi" "/subscribers/$imsi/policy" /tenants "/tenants/$tid" \
		/accounts "/accounts/$aid" /jobs /reconcile /charging /edges /radsec "/tenants/$tid/radsec" /audit \
		"/tenants/$big/bulk" "/tenants/$big/bulk?op=policy" "/tenants/$big/bulk?op=terminate"; do
		t=$(date +%s%N)
		st=$(http -S -q -O /dev/null "$URL$p" < /dev/null 2>&1 | grep -m1 -o 'HTTP/[0-9.]* [0-9]*' | awk '{print $2}' || true)
		printf '%s\t%s\t%s ms\n' "$p" "${st:-失敗}" "$(ms $t)"
	done
	;;
account)
	email=${1:?メール} role=${2:?役割}
	psqlc -v email="$email" -v role="$role" -v tenant="${3:-}" <<-'SQL'
		INSERT INTO accounts (email, role, tenant_id, user_handle, created_by)
		VALUES (:'email', :'role', nullif(:'tenant', '')::bigint,
		        decode(md5(random()::text) || md5(random()::text), 'hex'), 'aka-upg')
		RETURNING 'account', id, email, role, tenant_id;
	SQL
	;;
bulk)
	tenant=${1:?テナント} state=${2:?active か inactive}
	n=$(psqlc -c "SELECT count(*) FROM subscribers WHERE tenant_id = $tenant AND deleted_at IS NULL")
	echo "対象: $n 人"
	form="bulk_op=state&state=$state&reason=aka-upg"
	for p in preview ""; do
		t=$(date +%s%N)
		st=$(http -S -q -O /dev/null --post-data "$form" "$URL/tenants/$tenant/bulk${p:+/$p}" < /dev/null 2>&1 |
			grep -m1 -o 'HTTP/[0-9.]* [0-9]*' | awk '{print $2}' || true)  # 303 の転送先に wget が POST し直すので最初の応答だけ
		printf 'POST /tenants/%s/bulk%s\t%s\t%s ms\n' "$tenant" "${p:+/$p}" "${st:-失敗}" "$(ms $t)"
	done
	for _ in $(seq 120); do
		s=$(psqlc -c "SELECT state FROM bulk_jobs WHERE tenant_id = $tenant ORDER BY id DESC LIMIT 1")
		case $s in queued | running | validated) sleep 1 ;; *) break ;; esac
	done
	psqlc <<-SQL
		SELECT 'job', id, kind, state, created_role, total, ok_count, failed_count, unprocessed_count, unchanged_count, skipped_count,
		       file_enc IS NULL AS file_gone, reason, queued_at - created_at, finished_at - started_at
		FROM bulk_jobs WHERE tenant_id = $tenant ORDER BY id DESC LIMIT 1;
		SELECT 'check_needed', count(*) FROM subscribers WHERE tenant_id = $tenant AND check_needed;
	SQL
	;;
restore-sql)
	psqlc -c "DO \$\$ BEGIN
  IF to_regclass('login_sessions') IS NOT NULL THEN DELETE FROM login_sessions; END IF;
  IF to_regclass('login_flows') IS NOT NULL THEN DELETE FROM login_flows; END IF;
END \$\$" && echo "restore-sql: 通った"
	;;
logs)
	docker logs $OS 2>&1 | tail -n "${1:-50}"
	;;
clean)
	docker rm -f $OS $PG 2>&1 | tail -2 || true
	docker volume rm $VOL 2>&1 || true
	docker network rm $NET 2>&1 || true
	sudo rm -rf $W
	docker ps -a --format '{{.Names}}' | grep -c aka-upg || true
	;;
*)
	echo "段: setup compose counts migrate start stop account pages bulk restore-sql logs clean" >&2
	exit 2
	;;
esac
