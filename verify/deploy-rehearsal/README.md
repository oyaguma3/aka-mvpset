# 配置のリハーサル（検証機）

段階 5 の手順 5-1 で、VPS を契約する前に `deploy/` の部品と [配置の手順書](../../docs/deployment.md) の流れを検証機で確かめた道具と結果です。確認事項 D16（概要 §18.11 の後の 5-1 の記録）によります。2026-12 に、ops-pc を別の PC へ移す場面（`move` の段。手順書 §11.1）を足しました。

## 作り

```
検証機（ホストの設定は変えない）
 ├─ rh-inet 172.30.0.0/24（インターネットの代わり。ゲートウェイ .1 がホスト＝手元の回線の代わり）
 │    rh-data .10・rh-mgmt .11・rh-mon .12・rh-edge-01 .21・rh-edge-02 .22（Debian 13、VPS の代わり。sshd が動く）
 │    rh-ap .30（インターネットの AP の代わり）
 │    rh-ops-pc .100（deploy/ops-pc のイメージ。監視用の PC の役）
 │    rh-ops-pc2 .101（move の段で足す 2 台目。移した先の PC の役）、rh-slack .40（move の段の偽の Slack の受け口）
 ├─ rh-int-<ノード>（ノードごと）: rh-<ノード>-svc（Docker が公開するポートの先のコンテナの代わり）
 └─ 監視の compose（rh-monitor。ホストの Docker で動かす）と、偽の Slack の受け口
```

- WireGuard は各コンテナの中の wireguard-go（Debian のパッケージ）で、wg-quick がカーネルのモジュールの代わりに使う。nftables は各コンテナのネットワークの名前空間の中だけに当たる。
- Docker の公開ポートの代わりに、ノードの中で prerouting の DNAT を置き、別のネットワークの受け口のコンテナへ送る（表 `ip rhnat`。リハーサルだけ）。実物の Docker と同じく forward を通るので、表 `inet aka` の `published` の鎖を確かめられる。
- `bootstrap.sh` と `apply-host.sh` は `AKA_NO_SYSTEMD=1` で動かす（systemd がないので、wg-quick と nft を直接動かし、docker・node・monitor の段は飛ばす）。`bootstrap.sh` は `docker exec` で root として動かす（VPS では KAGOYA の鍵で SSH）。
- コンテナ・ネットワーク・イメージの名前はどれも `rh-` で始める。**検証機の 2 台目では本物の ops-pc（コンテナ `ops-pc`、イメージ `aka-ops-pc:dev`）が動いているので、同じ名前を使わない**（2026-11-05 の版は `ops-pc` という名前で作り、`teardown` で消していた。本物を置いた後にそのまま動かすと本物を消すので、2026-12 に直した）。
- `move` の段は、2 台目の ops-pc（名前 `pc2`）と新しい作業ユーザーの鍵を「移した先の PC」の役にして、足す → 確かめる → 1 台目を外す、を通す。移した先の作業のディレクトリは `work/new/`（`inventory.env` の写しに、自分の入り方と鍵を書いたもの）。取得の失敗の知らせは、偽の Slack の受け口（`rh-slack`）で受ける。
- 監視は、ホストの Docker で `deploy/monitor/compose.yaml` を起動し、ホストの textfile を読む node_exporter を重ねた（`compose.rehearsal.yaml`。リハーサルの中で作る）。`textfile.sh` をホストで動かし、止めたコンテナの警告が Alertmanager から偽の Slack の受け口に届くまでを見る。

| ファイル | 内容 |
|---|---|
| `rehearsal.sh` | 台本（`all`・`up`・`boot`・`apply`・`logrotate`・`test`・`rollback`・`close`・`pull`・`move`・`monitor`・`teardown`） |
| `Dockerfile.node`・`node-entry.sh` | ノードの役のイメージ（Debian 13.7、sshd） |
| `svc.py` | 受け口（TCP・UDP で返事をする）と試し |
| `results/` | 結果 |

## 動かし方

検証機の `~/aka-work/deploy-rehearsal/repo` に、本リポジトリの `deploy/` と `verify/deploy-rehearsal/` と `versions.env` を置く。

```bash
cd ~/aka-work/deploy-rehearsal && repo/verify/deploy-rehearsal/rehearsal.sh all > run-all.log 2>&1
```

結果は `work/results.tsv`。片付けは `rehearsal.sh teardown` の後に `work` を消し、`docker image prune -af`・`docker builder prune -af`。

## 結果（2026-11-05、2026-12-04、2026-12-07）

**102 項目すべて PASS**（`results/results.tsv` の 107 行。描き出し `R-render` は 6 回。2026-12-07 に、`logrotate` の段（6 項目）を足し、最初から `all` で通した。検証機の 1 台目で動かした）。2026-12-04 は `logrotate` の段のない 96 項目（`move` の段を足した回）で、すべて PASS だった。2026-11-05 は `move` の段のない 62 項目で、すべて PASS だった。

| 番号 | 確かめたこと |
|---|---|
| B | `bootstrap.sh` が 5 ノードで終わる。`PermitRootLogin no`。作業ユーザー `aka` で公開のアドレスに入れる |
| R・A | 描き出し。`apply-host.sh`（files・wg・nft）が 5 ノードで終わり、規則を当てた後に新しい SSH で確かめられる |
| L | データ面と管理面の logrotate の設定が、VPS と同じ権限のログのディレクトリ（作業ユーザーの持ち物で、グループが書ける 775）で誤りを出さず、実際に動かすとログが切り替わる。`su` の行を外した設定は同じディレクトリで「安全でない権限」として断られる（この確かめが効いていること）。2026-12-07 に足した |
| W | `wg-svc`: データ面と管理面がそれぞれ 3 つとハンドシェイクする。`wg-ops`: 監視ノードが 5 つとハンドシェイクする。エッジどうしはつながらない。監視ノードは中継しない |
| P | 公開ポート（DNAT の後）: RADIUS はエッジからだけ、aka-vecgen・aka-radius の管理API は管理面からだけ、CRL の配布はエッジからだけ、エッジの管理API は管理面からだけ、テナントのポートはインターネットから、監視の画面は ops-pc からだけ。インターネットからの RADIUS とエッジの管理API は断る |
| I | node_exporter は監視ノードからだけ。インターネットからの SSH（手元のアドレス以外）と 9100、`wg-svc` からの SSH は断る |
| S | 手元から ops-pc と監視ノードを踏み台にしてデータ面・エッジに入れる |
| N | 規則を当てて確かめないと、60 秒で前の規則に戻る（閉め出されたときの戻り道） |
| C | `BOOTSTRAP_SSH_FROM` を空にして `wg-ops` を通して送り直すと、公開のアドレスへの SSH は断られ、`wg-ops` を通しては入れる |
| G | ops-pc の `pull.sh` が 5 ノードから取りに行ける。`pull` は書けない・シェルを動かせない・踏み台の転送は各ノードの 22 番だけ |
| V | ops-pc を別の PC へ移す（手順書 §11.1）。2 台目（名前 `pc2`）が自分の名前の行を出す。2 台目と新しい作業ユーザーの鍵を足した設定を、1 台目の経路で 5 ノードに送れる。監視ノードは `wg-ops` を置き直さずに相手を足す（インターフェースが同じ）。足した後も 1 台目の経路で入れ、監視ノードが 6 つとハンドシェイクする。新しい経路と新しい鍵で入れ、監視の画面に届き、2 台目の `pull.sh` が 5 ノードから取れ、1 台目も並んで動く。1 台目を外した設定を新しい経路で送ると、新しい経路では 5 ノードに入れ、1 台目の ops-pc・古い作業ユーザーの鍵・1 台目の pull の鍵はどれも断られる（外す前は通ることも見た） |
| V12〜V16 | 取得の失敗の知らせ: 成功したときは知らせない。取れないノードがあると `pull.sh` は失敗で終わり、ノードの名前が ops-pc の名前つきで Slack の形で届く（`results/slack-ops-pc.jsonl`）。取得が動いていないと知らせ、続けて呼んでも 1 日に 1 回 |
| M | 描き出した `prometheus.yml` と `rules.yml` が promtool、`alertmanager.yml` が amtool の検査を通る。監視の compose が healthy、Grafana のダッシュボード。`textfile.sh` → node_exporter → Prometheus → 警告（`ContainerNotRunning`）→ Alertmanager → Slack の形の通知 |

## 試して分かったこと（部品を直した）

- **規則が返事のパケットを落としていた**: `published` の鎖は DNAT 済みの接続の両方向に当たる。実物の Docker では返事はコンテナの橋（`br-*`）から来て通るが、規則としては許した接続への返事を明示して通すのが正しいので、先頭に `ct direction reply accept` を足した。
- **OpenSSH 10 の `PerSourcePenalties` で締め出された**: 認証しないまま閉じた接続（台本の `nc -z` の確かめ）があると、その送信元をしばらく断る（`Not allowed at this time`）。配置では SSH はどれも 1 つの送信元（監視ノードへは ops-pc、各ノードへは監視ノード）から届くので、締め出されると入口がなくなる。nftables で絞ってある送信元だけを `PerSourcePenaltyExemptList` で外すようにした（`render` が描き出す）。
- **取ったファイルが検証機のユーザーから読めなかった**: ops-pc の中の root で書くため。`pull.sh` が `data/` の持ち主に合わせ、本人だけが読める形にした。
- `sudo` を通すと `AKA_NO_SYSTEMD` が渡らないので、`push-host` が渡すようにした（リハーサルだけで使う切り替え）。
- 確認事項 D13 の「ACL で読み取りだけを与える」は、各ノードがファイルを 600 で作ると効かないので、`backup.sh` が root で `/srv/aka-pull` に写す形に改めた（手順書 §10）。

- **監視ノードの WireGuard を置き直すと、各ノードに届かない時間ができる**（2026-12-04、`move` の段の 1 回目）: 相手を足すために `wg-quick down`・`up` をすると、監視ノードは相手の今の場所を忘れる。keepalive しか流していない相手（各ノード）は、鍵の更新（最長で 2 分あまり）まで新しくつなぎ直さないので、その間は監視ノードから届かない（置き直した直後に測って 16 秒。監視ノードの次に送ったノードへの送り込みが 4 台とも失敗した）。`apply-host.sh` の `wg` の段を、動いていて相手だけが変わったときは `wg syncconf` で相手の足し引きだけを当てる形に直した。
- 台本は、前の実行が終わってから流す。2026-12-04 に、1 回目の実行が監視の段を動かしている間に片付けて流し直し、古い実行が新しい実行の試験用のコンテナ（`rh-alert-test`）を消して M7 が失敗した（部品の不具合ではない。片付けてから最初から通し直した）。

- **データ面と管理面の logrotate が、導入のときから毎日失敗していた**（2026-12-07 に VPS で見つけた）: ログのディレクトリ（`logs_on_host`）は `/opt` に置いたときの権限のまま、作業ユーザーの持ち物でグループが書ける（775）。logrotate は、`su` の指定がないとそういうディレクトリのファイルを「安全でない権限」として全部飛ばし、失敗で終わる。リハーサルは実物のログのディレクトリを持たず、logrotate を動かしていなかったので見えなかった。`deploy/host/logrotate/` の data・mgmt に `su root root` を足し、`logrotate` の段で、同じ権限のディレクトリで実際に切り替わることと、`su` を外すと断られることを確かめる形にした。失敗は `textfile.sh` の `aka_logrotate_failed` と警告 `LogrotateFailed` で分かる（手順書 §9.2・§10）。

## 確かめていないもの（5-3〜5-6 で VPS の上で確かめる）

- systemd の単位（`wg-quick@`、nftables、docker の起動の順、timer）の実際の動き。`systemd-analyze verify` は手元で文法だけを見た。
- docker-ce の導入と `daemon.json`、node_exporter の `network_mode: host`、各ノードの導入、`certs.sh`・`backup.sh` の実物での動き（`certs.sh` の mTLS の口からの読み取りは、手元の Go のサーバーで確かめた）。
- KAGOYA のセキュリティグループ（ポートの範囲、外向きの通信）、インターネット越しの AP と実際の送信元のアドレス、外形監視、Slack の本物の webhook、`build-images` の束を VPS で読み込むこと。
- ops-pc を移す流れ（`move` の段）を VPS と実物の PC で通すこと。リハーサルは systemd のないコンテナと wireguard-go で、`wg syncconf` をカーネルの WireGuard に当てること、実物の PC の起動のときの動き（Docker と ops-pc が上がること）、社内のネットワークからの接続、`data/` の写し、Slack の本物の webhook は確かめていない。
