# 配置の手順書（VPS）

- 状態: 段階 5 の手順 5-1 で書いた（2026-11-05）。v1.1.0（2026-12）で、顧客の入口の扱い（§8.2）、v1.0.0 から上げる手順（§8.6）、KEK の行（§12）を足した。v1.2.0（2026-12）で、§8.6 を aka-ossbss だけが変わる版に上げる形にした。2026-12 に、ops-pc を別の PC へ移す手順（§11.1。VPS にはまだ当てていない）、置く PC の前提、取得の失敗の Slack への知らせ（§11）を足した。検証機のリハーサル（`verify/deploy-rehearsal/`）で WireGuard・nftables・SSH・取得の流れを確かめた。VPS の上の確かめは 5-3〜5-6 で行い、分かったことで直す。
- 位置づけ: MVP セットのノードを VPS に置く手順の正本。各ノードの中の導入は各ノードの運用ガイドに従い、本書は VPS とノードの間（ホスト、WireGuard、nftables、Docker、イメージ、監視、ログとバックアップの取得）を受け持つ。決めたことは要件と構成の概要（以下「概要」）§18.11 の S5-1〜S5-17 と、5-1 の確認事項 D1〜D16（概要 §18.11 の後の記録）。
- ユーザー（事業者の契約者）の作業は [deployment-console.md](deployment-console.md) に分けた。
- 部品は `deploy/`（[deploy/README.md](../deploy/README.md)）。本物の値（公開のアドレス、ドメイン、WireGuard の公開鍵）は手元の `inventory.env` に書き、リポジトリに入れない。

## 1. 構成とアドレス

| ノード | 名前（SSH） | 置くもの | 大きさ（KAGOYA） |
|---|---|---|---|
| データ面 | `aka-data` | aka-radius（auth・acct・admin、Valkey、Fluent Bit）、aka-vecgen（Valkey） | 4 GB（4 コア・600 GB） |
| 管理面 | `aka-mgmt` | aka-ossbss（PostgreSQL、cloudflared）、aka-provisioner（Valkey、管理面の Fluent Bit）、radsec-ca | 4 GB |
| エッジ | `aka-edge-01`・`aka-edge-02` | radsec-edge（管理モード、テナントごとの radsecproxy、Fluent Bit） | 4 GB |
| 監視 | `aka-mon` | Prometheus、Alertmanager、Grafana、blackbox_exporter、外形監視、踏み台 | 2 GB（2 コア・200 GB） |
| 監視用の PC | `ops-pc` | 運用者の側の PC のコンテナ（検証の環境では検証機の 2 台目。商用では社内の業務用の PC。§11）。ログとバックアップを取りに行き、作業の入口になる | — |

どのノードにも node_exporter を置く。

**WireGuard**（D1・D2。概要 §5.3）:

| | `wg-svc`（サービス用） | `wg-ops`（運用用） |
|---|---|---|
| アドレス | 10.81.0.0/24。データ面 .1、管理面 .2、エッジ .11 から順に | 10.82.0.0/24。監視 .1、データ面 .2、管理面 .3、エッジ .11 から順に、ops-pc .100（移す間の 2 台目は .101。§11.1） |
| ポート | UDP 51820 | UDP 51821 |
| つなぎ方 | ハブを置かない。エッジ → データ面、エッジ → 管理面、管理面 → データ面（つなぎに行く側が Endpoint と 25 秒ごとの keepalive を持つ）。エッジどうしはつながない | 全員が監視ノードへつなぐ。監視ノードは中継しない（SSH は監視ノードを踏み台にする） |
| 通すもの | RADIUS（エッジ → aka-radius 1812・1813）、管理API（aka-provisioner → aka-vecgen 9443・aka-radius 9444・エッジ 9447）、CRL の取得（エッジ → radsec-ca 8449） | SSH、node_exporter（9100）、ログとバックアップの取得、監視の画面（3000・9090・9093） |

**公開する口**（インターネット側）: 全ノードの WireGuard の UDP（`wg-svc` は監視ノード以外、`wg-ops` は全ノード）と、エッジのテナントのポート（TCP 20000〜21999）だけ。最初の導入の間だけ、手元の回線のアドレスから SSH（22）を受ける（D4）。

**手元の値**: `deploy/inventory.env.example` を作業ディレクトリに写して `inventory.env` にし、公開のアドレスなどを書く。`deploy/bin/render inventory.env out` が `out/<ノード>/` に各ノードに置く設定を、`out/ssh_config` に手元の SSH の設定を描き出す。秘密鍵は描き出さない（WireGuard の秘密鍵は各ノードの `/etc/wireguard/<if>.key` を `PostUp` で読む）。

## 2. ユーザーの作業

[deployment-console.md](deployment-console.md) のとおり、ユーザーが KAGOYA のコントロールパネルで、ログイン用認証キー、セキュリティグループ、インスタンス 5 台を作り、公開のアドレスと鍵のファイルの置き場所を Claude に渡す。DNS のレコードはテナントを置くとき（§8.5）にユーザーが登録する。

- KAGOYA のセキュリティグループは宛先ポートを 1 つしか書けない（範囲は不可）。外向き・内向きを分ける設定もない（2026-11 にユーザーが確かめた）。そのため次のように扱う。
  - エッジのテナントのポート（TCP 20000〜21999）はセキュリティグループに書かない。エッジはテナントを置く前にセキュリティグループを外し、ホストの nftables だけで守る（確認事項 K1。§8.3）。
  - インスタンスを作ったら、最初に各ノードで、外向きの通信への応答（apt、名前の解決、HTTPS、WireGuard）が通るかを確かめる。断られていたら、全ノードからセキュリティグループを外す（確認事項 K2。§3）。

## 3. 最初の導入（各ノード）

1. 手元で作業用の SSH の鍵を作る（初めてのときだけ）。

   ```bash
   ssh-keygen -t ed25519 -C aka-mvp -f ~/.ssh/aka_mvp_ed25519
   ```

2. `inventory.env` の `ADMIN_SSH_KEY` に公開鍵を、`BOOTSTRAP_SSH_FROM` に手元の回線の公開のアドレスを書き、描き出す。手元の `~/.ssh/config` の先頭に `Include <作業>/out/ssh_config` を足す。

   ```bash
   deploy/bin/render "$WORK/inventory.env" "$WORK/out"
   ```

3. 各ノードで `bootstrap.sh` を root として 1 回動かす。KAGOYA の Debian 13 はユーザー `debian`（sudo はパスワードなし）で入る作りなので、KAGOYA の鍵で `debian` として入り `sudo` で動かす（この 1 回だけ。最後に `AllowUsers aka pull` で `debian` と root では入れなくなる。2 回動かしても同じ結果になる）。時刻（Asia/Tokyo と NTP）、ホスト名、パッケージ、自動の更新（セキュリティだけ、自動の再起動なし）、作業ユーザー `aka`（sudo はパスワードなし。段階 5 の間だけ）、取得のユーザー `pull`、WireGuard の鍵を作る。

   ```bash
   ssh -i ~/.ssh/<KAGOYA の鍵>.key debian@<公開のアドレス> "sudo bash -s -- data '$(cat ~/.ssh/aka_mvp_ed25519.pub)'" < deploy/host/bootstrap.sh
   ```

   最後に出る `WGSVC_PUB_*`・`WGOPS_PUB_*` の行を `inventory.env` に貼る。bootstrap の `apt-get` が通らなければ、セキュリティグループが外向きの通信への応答を断っている（K2）。ユーザーに全ノードから外してもらってやり直す。続けて `ssh aka-data-pub` で `aka` として入れることを確かめる。

4. ops-pc を置く PC（検証の環境では検証機の 2 台目）で ops-pc を起動し（§11）、出る `WGOPS_PUB_pc` と `PULL_SSH_KEY` を `inventory.env` に貼って、もう一度描き出す。

SSH は鍵だけで、root では入らせない。`AllowUsers aka pull`。最初の導入が終わったら、SSH は `wg-ops` からだけ（nftables）受け、セキュリティグループの 22 番も閉じる（§4.3）。

- KAGOYA の Debian 13 のひな形には `/etc/apt/sources.list.d/debian.sources_`（拡張子の違う写し）があり、apt が「拡張子が違うので無視した」と出す。害はないので残す（段階 5 で見つけた）。
- SSH はどれも 1 つの送信元から届く（監視ノードへは ops-pc、各ノードへは監視ノード）。OpenSSH 10 の `PerSourcePenalties` は、認証しないまま閉じた接続などがあるとその送信元をしばらく締め出すので、入口がなくなる（リハーサルで起きた）。nftables で絞ってある送信元だけを `PerSourcePenaltyExemptList` で外す（`/etc/ssh/sshd_config.d/20-aka-wg.conf`。`render` が描き出す）。

## 4. WireGuard と nftables

### 4.1 置く

公開鍵がそろったら描き出し、ノードごとに設定を置いて WireGuard と nftables を上げる。最初は公開のアドレスで入る（`AKA_SSH=aka-<ノード>-pub`）。順は監視 → データ面 → 管理面 → エッジ（つなぎに行く先を先に上げる）。

```bash
deploy/bin/render "$WORK/inventory.env" "$WORK/out"
AKA_SSH=aka-mon-pub deploy/bin/push-host "$WORK/out" mon files wg nft
```

`nft` の段は規則を当てた後 60 秒の内に確かめを待つ。**別の端末で新しく SSH で入れることを確かめて**から `sudo aka-nft-confirm` を動かす。動かさなければ前の規則に戻る（閉め出されたときのため。それでも入れなければ事業者のコンソールから入る）。

```bash
ssh aka-mon-pub sudo aka-nft-confirm
```

確かめ:

```bash
ssh aka-mon-pub sudo wg show
```

`latest handshake` が出ていること（つなぎに行く側を上げた後）。

`wg` の段は、初めてのときと、アドレス・MTU・ポートを変えたときだけ WireGuard を置き直す。動いていて相手（`[Peer]`）だけが変わったときは、置き直さずに相手の足し引きだけを当てる（`wg syncconf`）。置き直すと、keepalive しか流していない相手は鍵の更新（最長で 2 分あまり）までつなぎ直さず、その間は届かない。監視ノードでは全ノードへの SSH と数値の取得が止まる（ops-pc を移すリハーサルで分かった。§11.1）。

`wg-ops` は MTU を 1280 にしてある（`render` が描き出す）。ops-pc は手元の回線を通るため、既定の 1420 では包んだパケットが経路の MTU を超えて落ち、SSH が鍵交換の途中で止まった（2026-11 に KAGOYA で起きた。確認事項 K3）。`wg-svc`（VPS どうし）は既定のまま。全ノードを上げたら、手元から `ssh aka-data`（ops-pc と監視ノードを経由）で入れることを確かめる。

### 4.2 規則（`/etc/nftables.d/aka.nft`）

- 表 `inet aka` だけを作り直す。Debian の既定の `/etc/nftables.conf` は `flush ruleset` で Docker の規則まで消すので、`deploy/host/nftables.conf`（`include` だけ）に置き換える。Docker は今のとおり iptables（nft の互換）で自分の表を持つ。
- 入ってくるもの（input）は既定で拒否。受けるのは、確立済み、ICMP（上限つき）、WireGuard の UDP、`wg-ops` から監視ノードの SSH と 9100、最初の導入の間だけ手元からの 22。
- **Docker が公開したポートは、DNAT の後に forward を通る**（input ではない）。Docker の鎖より先（`priority filter - 1`）で、DNAT 済みのものを元の宛先ポートで絞る。

| ノード | 外から受ける公開ポート |
|---|---|
| データ面 | `wg-svc` のエッジから UDP 1812・1813、`wg-svc` の管理面から TCP 9443・9444 |
| 管理面 | `wg-svc` のエッジから TCP 8449 |
| エッジ | `wg-svc` の管理面から TCP 9447、インターネットから TCP 20000〜21999 |
| 監視 | `wg-ops` の ops-pc から TCP 3000・9090・9093 |

- 送信元はトンネルのアドレス（送り出す側の Docker が MASQUERADE するので、エッジから届く RADIUS の送信元はエッジの `wg-svc` のアドレス）。aka-radius の RADIUS クライアントもこのアドレスで登録する（§8.2）。
- 許した接続への返事（`ct direction reply`）は通す。ほかの公開ポートへの外からの接続は落とす（`counter` で数える）。ループバックに公開したポート（aka-vecgen の 8443、aka-provisioner の 9446、Fluent Bit の 24224）は外から届かない。
- 規則を変えたら描き直して `push-host … files nft`。

### 4.3 最初の導入を閉じる

全ノードの `wg-ops` が上がり、`ssh aka-<ノード>` で入れるようになったら、`inventory.env` の `BOOTSTRAP_SSH_FROM` を空にして描き直し、全ノードに `files nft` を送る。ユーザーにセキュリティグループの 22 番を閉じてもらう（[deployment-console.md](deployment-console.md) §3）。

## 5. Docker

```bash
deploy/bin/push-host "$WORK/out" data docker
```

- Docker の apt のリポジトリから docker-ce `5:29.10.0-1~debian.13~trixie`（段階 6-5 の C6-5 で 5 台を 29.9.3 から上げた版）・containerd.io `2.4.2-4~debian.13~trixie`（段階 5 の T5-10・T5-24 でエッジに 150 テナントと AP の接続 740 本を載せたまま上げて確かめた版）と compose プラグインを入れ、`apt-mark hold` で固定する（D6）。docker-ce の推奨の docker-ce-rootless-extras も同じ版で入れて固定する（省くと最新の版が入る。2026-11-11 に 29.9.3 が入った）。containerd.io も固定する（固定しないと `apt-get upgrade` で計画なしに containerd が入れ替わる）。
- 上げるときは `deploy/host/apply-host.sh` の `DOCKER_VERSION`・`CONTAINERD_VERSION` を変え、1 台ずつ `push-host … <ノード> docker` で送る（版が違えば上げて固定し直す。compose プラグインも一緒に今の版に上げる）。dockerd と containerd は再起動するが、コンテナは live-restore で動き続け、張ったままの接続も切れない（edge-02 で確かめた。dockerd の再起動だけなら約 16 秒、更新は約 27 秒で dockerd が応える）。パッケージの更新は docker.socket も作り直すので、エッジの agent（`/var/run/docker.sock` をファイルでマウントしている）は古いソケットを見たまま届かなくなり、約 1 分後に自分で終わって作り直され、つなぎ直す（radsec-edge の運用ガイド 10.1。この間に反映を始めると agent に届かず失敗しうるので、エッジの更新の後は agent が戻ってから反映する）。dockerd の再起動（`systemctl restart docker`）だけなら docker.socket は変わらず、agent は 1 秒ほどでつなぎ直す。段階 6-5 で docker-ce だけを 29.10.0 に上げたとき（containerd.io は同じ版）も同じで、更新は 1 台 14〜17 秒、エッジは agent だけが作り直され（始めてから 81 秒で戻った）、ほかのコンテナは作り直しも再起動もなく、データ面はヘルスが starting に戻って 43 秒で healthy に戻った（その間を textfile の採取が拾い `ContainerUnhealthy` が pending になる）。外形監視は途切れなかった。
- `/etc/docker/daemon.json` は全ノード同じ（`deploy/host/daemon.json`: `userland-proxy: false`、`live-restore: true`、json-file のローテーション）。変えると dockerd を再起動する。
- systemd の設定（`docker.service.d/10-aka-wireguard.conf`）で、docker を `wg-quick@wg-svc`・`wg-quick@wg-ops` の後に起動する（WireGuard のアドレスで公開するポートがあるため。D7）。再起動すると nftables → WireGuard → docker の順に上がる（2026-11-11 に edge-02 で確かめた）。
- エッジだけ `fs.inotify.max_user_instances = 1024`（radsec-edge の運用ガイド 10.1）。
- `aka` を docker のグループに入れる。

## 6. リポジトリの中身を置く

各ノードの compose と文書は、`versions.env` のコミットから `git archive` で作ったもの（`deploy/bin/build-images` が `<作業>/src/<リポジトリ>.tar` を作る）を `/opt/<リポジトリ>` に置く（D8）。エッジのデータは今のとおり `/var/lib/radsec-edge`。

```bash
ssh aka-data 'sudo install -d -o aka -g aka /opt/aka-radius /opt/aka-vecgen'
ssh aka-data 'tar -xf - -C /opt/aka-radius' < "$WORK/src/aka-radius.tar"
```

`.env` と秘密の値は各ノードの運用ガイドのとおりに作る（`/opt/<リポジトリ>` の中。git の管理の外）。

更新で置き直すときは、aka-radius の `deployments/sources/` と aka-provisioner の `audit/`・`downstreams/` がコンテナの UID（65532）の持ち物になっていて、中の見本のファイル（`*.example.json`・`.gitignore`）を書けず、tar が失敗で終わる（ほかのファイルは置かれ、見本の中身は変わらない。段階 5 で見つけた）。置き直しではこの 3 つを外す（`--anchored` で先頭からの名前に限る。付けないと `internal/audit/` なども外れる）。

```bash
ssh aka-data 'tar -xf - -C /opt/aka-radius --anchored --exclude=deployments/sources' < "$WORK/src/aka-radius.tar"
ssh aka-mgmt 'tar -xf - -C /opt/aka-provisioner --anchored --exclude=audit --exclude=downstreams' < "$WORK/src/aka-provisioner.tar"
```

## 7. イメージ

```bash
deploy/bin/build-images "$WORK"
ssh aka-data 'gunzip | docker load' < "$WORK/images/data.tar.gz"
```

- `versions.env` のコミットからビルドする（VPS の上ではビルドしない。概要 §17.3）。束は役ごと（`data`・`mgmt`・`edge`・`mon`）。`images.txt` に名前と ID、`SHA256SUMS` に作ったファイルの SHA-256 を残す。外形監視の eapaka_test も `versions.env` の `EAPAKA_TEST_REF` から作る。
- リリース（タグ `mvpset-v*`）の束は CI が作る（`.github/workflows/build-images.yml`。段階 6-1 の K6-6）。手で動かすこともできる（GitHub の Actions の画面か `gh workflow run build-images.yml -R oyaguma3/aka-mvpset --ref <ブランチ>`）。CI は各リポジトリを固定のコミットで取り出して同じ `build-images` を動かし、束を読み込み直して ID が `images.txt` と一致することを確かめ、artifact（90 日）に置く。取り方:

  ```bash
  gh run list -R oyaguma3/aka-mvpset --workflow build-images.yml
  gh run download <run の ID> -R oyaguma3/aka-mvpset -D "$WORK/ci-<タグ>"
  cd "$WORK/ci-<タグ>/mvpset-images-<タグ>-<短いコミット>" && sha256sum -c SHA256SUMS
  ```

  中身は手元のビルドと同じ形（`images/`・`src/`・`bin/`）。radsecproxy のイメージは作るたびに ID が変わるので、CI の束をエッジに読み込むと全テナントが「古い」になる（§8.4）。artifact は GitHub にログインした人なら取れる（公開のソースから作った秘密を含まないもの。レジストリには置かない）。
- イメージの名前: aka-radius・aka-provisioner・radsec-ca・radsec-edge は `<名前>:<短いコミット>` なので、各 `.env` の `RADIUS_VERSION`・`PROVISIONER_VERSION`・`CA_VERSION`・`EDGE_VERSION` に `images.txt` の最後の行の値を入れる。aka-vecgen・aka-ossbss は compose に `image:` がないので、compose が付ける `aka-vecgen-aka-vecgen:latest`・`aka-ossbss-aka-ossbss:latest`（プロジェクト名はディレクトリの名前）に合わせてある。
- 起動は `docker compose up -d --no-build`（ビルドしない）。
- radsecproxy のイメージ（タグはエッジのソースの `compose.yaml` から読む。段階 6-5 から `radsec-edge/radsecproxy:1.11.5-pc2`、その前は `1.11.4-pc1`）も毎回作り直す（Debian の更新、とくに OpenSSL を届けるため。段階 6-0 の U6-6）。作り直すと ID が変わるので、エッジに読み込むと全テナントが「古い」になり、§8.4 の手順で段階的に反映し直す。前のイメージはエッジで消さない（前の形に戻すのに使う。agent が `keep-` のタグを付けて残す）。
- 公開のイメージ（valkey、postgres、fluent-bit、cloudflared、busybox、監視の部品）は VPS で `docker compose pull` する。取り込んだダイジェストは `docker image ls --digests` で記録する（段階 5 の締めで概要に書く）。

## 8. 各ノードの導入

各ノードの運用ガイドの導入の章に従う。`out/<ノード>/env-hints.txt` に、そのノードの `.env` に入れる WireGuard のアドレスなどを描き出してある。順はデータ面 → 管理面 → エッジ（運用ガイドの「先に導入する」に合わせる）。

- **設定の読み直しの `docker compose kill -s HUP` を受けたコンテナは、再起動の後に起き上がらない。** Docker がそのコンテナに「手で止めた」の印を付け、`unless-stopped` は起動のときにそれを起こし直さない（2026-11-11 に、HUP を送った aka-provisioner が管理面の再起動の後に止まったままになった。確認事項 T5-15）。そのため各ノードに `aka-compose-up.service`（`push-host … node` が有効にする）を置き、起動のときに `/etc/aka/compose-stacks` のスタックを `docker compose up -d --no-build` で起こす。動いているコンテナには何もしない。起動しないと決めたもの（radsec-ca・エッジの cloudflared。D10）は一覧に入れていない。スタックを足したら `render` の `compose_stacks` も直す。

### 8.1 データ面（aka-vecgen → aka-radius）

- aka-vecgen: 運用ガイド 2〜4 章。`.env` の `VECGEN_ADMIN_PUBLISH` を `wg-svc` のアドレスの 9443、`VECGEN_ADMIN_TLS_HOSTS` にそのアドレスを足す。データ面の Fluent Bit に送る重ね合わせ（`COMPOSE_FILE=compose.yaml:compose.fluent-bit.yaml`）。
- aka-radius: 運用ガイド 2〜4 章（`/opt/aka-radius/deployments`）。**`.env` に `COMPOSE_PROJECT_NAME=aka-radius` を書く**（ディレクトリの名前 `deployments` のままだと、プロジェクト名とボリューム名が `deployments` になる）。`RADIUS_UDP_BIND`・`RADIUS_ADMIN_BIND` を `wg-svc` のアドレスに。管理API のサーバー証明書の SAN にもそのアドレスを入れる（`admin-cert create -hosts aka-radius-admin,<アドレス>`）。aka-vecgen への共有ネットワークの重ね合わせ（`docker-compose.aka-av.yml`）。
- 両方とも `--no-build`。

### 8.2 管理面（aka-provisioner → aka-ossbss → radsec-ca）

- aka-provisioner: 運用ガイド 2〜3 章。登録簿 `downstreams/downstreams.json` の url はデータ面とエッジの `wg-svc` のアドレス（`env-hints.txt`）。`PROVISIONER_PUBLISH` はループバックのまま。
- aka-ossbss: 運用ガイド 2〜3 章。cloudflared も起動する（Tunnel のトークンは前の段階から使っている `ossbss-dev` のもの。S5-4）。顧客の入口（v1.1.0。aka-ossbss の運用ガイド 15 章）は本番のドメインを決めるまで開かない（`.env` に `OSSBSS_LOGIN_ORIGIN` を書かない。テナントの利用者も運用の入口から Access で入る）。開くときは、顧客用の公開ホスト名（Access のアプリを付けない）とレート制限のルール、Access のポリシーからテナントの利用者を外すことを、運用ガイド 2.1・15.1 のとおりに行う。
- radsec-ca: 運用ガイド 2 章と 3 章（管理モード、`compose.managed.yaml`）。`CA_BIND_ADDR` は管理面の `wg-svc` のアドレス（CRL の配布の口 8449）。**cloudflared は起動しない**（D10）。`docker compose up -d --no-build radsec-ca` のように、サービスの名前を指定して起動する。画面は要るときに SSH のポート転送で開く。
- データ面の aka-radius で、エッジの `wg-svc` のアドレスを RADIUS クライアントとして刻印を信頼する印をつけて登録する（aka-radius の運用ガイド 4 章。エッジごと）。

### 8.3 エッジ

- **テナントを置く前に、ユーザーにエッジからセキュリティグループを外してもらう**（[deployment-console.md](deployment-console.md) §3.3。K1）。外すまでは AP がテナントのポートにつながらない。
- radsec-edge の運用ガイド 10 章（管理モード）。版とイメージを上げるときは §8.4。`.env` は `env-hints.txt` のとおり（`EDGE_BIND_ADDR`・`EDGE_TLS_HOSTS` は `wg-svc` のアドレス、`EDGE_CRL_BASE_URL` は管理面の 8449、`EDGE_AGENT_PUBLISH_ADDR` は公開のアドレス、上流は aka-radius の `wg-svc` のアドレスの 1812・1813）。
- **cloudflared は起動しない**（D10）。`docker compose up -d --no-build radsec-edge radsec-edge-agent fluent-bit`。
- aka-provisioner の登録簿にエッジを足し、aka-ossbss の台帳に足す（aka-ossbss の運用ガイド 14.3）。

### 8.4 エッジを上げる（段階的な反映し直し）

エッジ（radsec-edge）の版とイメージは 1 台ずつ上げる。エッジは動いているテナントのコンテナを自動では作り直さないので、上げた後に aka-ossbss のエッジの詳細で古いテナントを選んで反映し直す（段階 6-0。radsec-edge の運用ガイド 10.9、aka-ossbss の運用ガイド 14.14）。

1. 束を読み込み、`.env` の `EDGE_VERSION` を改めて `docker compose up -d --no-build radsec-edge radsec-edge-agent fluent-bit`（§6・§7）。テナントのコンテナはそのまま動き、AP の接続は切れない。
2. 管理API の `/status` の `templates.staleTenants`（aka-ossbss のエッジの詳細の「古いテナント」）が出るまで待つ（整合のループは 1 分ごと）。
3. aka-ossbss で、まず外形監視のテナントを「今の形で反映し直す」。外形監視（`aka_probe_success`）と警告に問題がないことを確かめる。
4. 残りを少しずつ選んで反映し直す。1 件でも失敗したら止まる（Slack に警告 `EdgeApplyFailed` が出る。§9.5。中身はエッジの詳細とダッシュボードで見る）。
5. そのエッジの古いテナントがなくなってから、次のエッジを上げる。

- 前の形に戻すときも、aka-ossbss のエッジの詳細で選ぶ（「前の形に戻す」）。
- radsec-edge のコンテナのひな形の版が上がる版（radsec-edge の設計概要 §24.14 の U6-5）は、前の版のテナントが 0 になってから上げる。

### 8.5 テナントを置くとき

DNS のレコード（エッジの名前の A レコードと、スロットの名前の CNAME。aka-ossbss の運用ガイド 14.5）はユーザーが登録する（[deployment-console.md](deployment-console.md) §4）。

### 8.6 aka-ossbss だけが変わる版に上げる（v1.0.0 から v1.1.0、v1.1.0 から v1.2.0）

v1.1.0・v1.2.0 で変わったのは aka-ossbss だけ（ほかのノードは v1.0.0 と同じコミット）。管理面の aka-ossbss だけを入れ替え、データ面・エッジ・監視ノードには触れない（エッジに束を読み込むと radsecproxy のイメージの ID が変わり、全テナントが「古い」になって §8.4 の反映し直しが要るため）。

1. 上げる前に、本番の DB の写しで移行と画面を確かめられる（`verify/upgrade/`。2026-12-01 に v1.0.0 の VPS で v1.1.0 を、v1.1.0 の VPS で v1.2.0 を確かめた）。
2. aka-ossbss の運用ガイド 12 章（更新）の 1・2（DB のバックアップ、ジョブと締めが動いていないこと）。夜の処理（2:30〜6:00）は避ける。
3. タグの束の `images/mgmt.tar.gz` から aka-ossbss のイメージ（`aka-ossbss-aka-ossbss:latest`）だけを取り出して管理面で `docker load` する（手元の別の dockerd、例えば `docker:<版>-dind` のコンテナの中で束を読み込み、`docker save aka-ossbss-aka-ossbss:latest` する。ID が束の `images.txt` と同じになる）。読み込む前に、今のイメージに戻すためのタグを付けておく（例 `docker tag <今の ID> aka-ossbss-aka-ossbss:v1.1.0-f1e0985`）。`/opt/aka-ossbss` を `src/aka-ossbss.tar` で置き直す（§6）。`.env` は変えなくてよい（足した設定はどれも既定の値がある）。
4. `cd /opt/aka-ossbss && docker compose up -d --no-build aka-ossbss`。起動のときに移行が流れる（v1.1.0 は 0008〜0010、v1.2.0 は 0011）。healthy、起動のログの版、`check-downstream`（aka-provisioner）、公開のホスト名の 302 を確かめる。
- 束の mgmt をそのまま読み込むと、aka-provisioner と radsec-ca のタグも同じコミットから作り直したイメージに付け替わり、次にノードを再起動したときに `aka-compose-up.service` が 2 つを作り直す（中身は同じなので害はないが、触らないほうがよい）。そのため aka-ossbss のイメージだけを読み込む。
- v1.1.0 は 2026-12-01 に VPS で行い、作り直しは 8 秒、外形監視は途切れなかった（概要 §18.15）。
- 前の版に戻すときは、上げる前のバックアップから DB も戻す（移行した DB では前の版は起動しない。aka-ossbss の運用ガイド 11・12 章）。

## 9. 監視

### 9.1 node_exporter と監視ノード

```bash
deploy/bin/push-host "$WORK/out" data files node
deploy/bin/push-host "$WORK/out" mon files node monitor
```

- 各ノード: `/opt/aka-node` の node_exporter（`network_mode: host`、`wg-ops` のアドレスの 9100）と、textfile のスクリプトの timer（§9.2）、バックアップの timer（§10）、起動のときの `aka-compose-up.service`（§8）。
- 監視ノード: `/opt/aka-monitor` に Prometheus（30 日持つ）、Alertmanager、Grafana、blackbox_exporter（aka-ossbss の公開のホスト名）。版は compose で固定した（D11）。画面は `wg-ops` のアドレスだけで公開し、手元からポート転送で見る。

  ```bash
  ssh -L 3000:10.82.0.1:3000 -L 9090:10.82.0.1:9090 -L 9093:10.82.0.1:9093 aka-mon
  ```

  Grafana の `admin` の初めのパスワードは `/opt/aka-monitor/secrets/grafana-admin`。ダッシュボード「aka-mvpset の概要」（機械の状態）と「aka-mvpset のアプリの数」（§9.5）を置いてある。

### 9.2 数値と警告

各ノードの小さなスクリプトが node_exporter の textfile collector（`/var/lib/aka-textfile`）に書く。ノードのコードは変えず、監視にクライアント証明書を渡さない（S5-10）。

| スクリプト | 間隔 | 数値 |
|---|---|---|
| `textfile.sh` | 1 分 | `aka_docker_up`、`aka_container_running`・`aka_container_healthy`（再起動の方針のあるコンテナ）、`aka_process_rss_bytes`（dockerd・containerd）、`aka_wg_handshake_age_seconds` |
| `certs.sh` | 1 時間 | `aka_cert_not_after_seconds`（各ノードの管理API などのサーバー証明書、エッジのテナントのサーバー証明書）、`aka_crl_next_update_seconds`（エッジのテナントの CA の束の CRL） |
| `backup.sh` | 毎日 2:30 | `aka_backup_last_success_seconds`、`aka_backup_last_run_failed` |
| `probe.sh`（監視ノード） | 1 分 | `aka_probe_success`、`aka_probe_consecutive_failures`、`aka_probe_last_run_seconds` |

- `certs.sh` は `openssl s_client` でサーバー証明書を読む。mTLS の口は TLS 1.3 ではクライアント証明書を求める前に証明書が届くので読めるが、**各ノードのログに 1 時間に 1 回、クライアント証明書のない接続の拒否が出る**（aka-radius の `ADMIN_CLIENT_REJECTED` など。送信元は自分のアドレス）。radsec-ca の管理API はホストに公開しないので、コマンド（`server-cert`）で読む。
- 警告の規則は `deploy/monitor/prometheus/rules.yml`: ノードが落ちた、ディスク 80%、メモリー、エッジの使用量が容量の目安 2.8 GiB 超（30 分。T5-25）、数値が 5 分古い、Docker に届かない、コンテナが止まった・unhealthy、エッジの dockerd・containerd が 400 MiB 超（決定事項 28）、ハンドシェイクが 180 秒より古い、aka-ossbss の公開のホスト名に届かない、証明書の期限 14 日前、CRL の次の更新まで 2 日、バックアップが 26 時間ない・失敗、外形監視が 3 回続けて失敗・結果が 5 分ない。アプリの数からの警告は §9.5。

### 9.3 Slack への通知

Alertmanager は Slack の webhook に送る（S5-11）。webhook の URL は `/opt/aka-monitor/secrets/slack-webhook`（600、UID 65534）に置き、`docker compose restart alertmanager`。Slack アプリの作り方は [deployment-console.md](deployment-console.md) §5。

Alertmanager は警告の名前とノードでまとめ（`group_by`）、最初の知らせは 30 秒待って送る（`group_wait`）。同じまとまりの次の知らせは、前の知らせから 5 分空ける（`group_interval: 5m`）ので、**[解消] は [発生] から最短でも 5 分後に届く**（段階 5 の障害の通知の確かめで、Prometheus の上では発生の約 3 分後に解消していた）。実際に解消した時刻は Prometheus（Grafana）で見る。

### 9.4 外形監視

監視ノードに AP の役（Debian の radsecproxy。スロットごとに 1 つ）と eapaka_test を置き、1 分ごとに 2 台のエッジのスロットの名前（`primary`・`secondary`）へ EAP-AKA を最後まで通す（S5-12）。インターネット越しにエッジの公開のアドレスへつなぐ。

1. aka-ossbss で監視専用のテナント（例 slug `probe`）を作り、RadSec を有効にして 2 台に置き、AP を 1 台登録して証明書を発行する。監視専用の IMSI を両側に登録し、認可は監視の SSID だけにする（最小）。課金レコードに出るので、外部のシステムではこのテナントの ID で除く。
2. 監視ノードの `/opt/aka-probe` に `deploy/probe/` を置き、`probe.env`（600。`probe.env.example`）、`conf/ap.pem`・`ap.key`・`server-ca.pem`（`chown -R 65534:65534 conf`）、`/usr/local/bin/eapaka_test`（`build-images` の `bin/`）を置く。
3. `probe.sh conf` で radsecproxy の設定を作り、`PROBE_VERSION` を `images.txt` の値にして `docker compose up -d --no-build`。`deploy/probe/systemd/` の `aka-probe.timer` を有効にする。

### 9.5 アプリの数（KPI）

データ面と管理面の Fluent Bit が、ログの `event_id` ごとの行数を数え、Prometheus が `wg-ops` で取る（段階 6-1。概要 §18.13 の S6-7、確認事項 K6-2〜K6-5）。ノードのコードとリポジトリの Fluent Bit の設定は変えず、`deploy/node/metrics/` の設定がノードの設定を `includes` で読んで、数える処理と口（2021）だけを足す。

| 数（counter） | ノード | ラベル |
|---|---|---|
| `aka_auth_log_events_total` | data（aka-radius の auth） | `event_id`・`level`・`reason`・`source_id`・`eap_type` |
| `aka_acct_log_events_total` | data（aka-radius の acct） | `event_id`・`level`・`reason` |
| `aka_vecgen_log_events_total` | data（aka-vecgen） | `event_id`・`level`・`reason` |
| `aka_ossbss_log_events_total`・`aka_provisioner_log_events_total` | mgmt | `event_id`・`level` |
| `fluentbit_*`（Fluent Bit 自身。出力の誤り・捨てた行など） | data・mgmt | `name` など |

- IMSI・テナント・NAS-Identifier はラベルにしない。項目のない行は、そのラベルなしで数える。`eap_type` は EAP の種類の番号（23 が EAP-AKA、50 が EAP-AKA'）。
- `event_id` の意味は aka-radius の D-04 ログ仕様設計書、aka-vecgen・aka-ossbss の運用ガイド。拒否はひとまとめの `event_id` がないので、D-04 で結果が Reject になる `event_id` を並べた記録の規則 `aka:auth_reject:rate5m`・`aka:auth_reject_by_reason:rate5m` で見る（成功は `aka:auth_success:rate5m`）。
- `RADIUS_OVERLOAD` は 1 秒に 1 行に間引くので、行数は捨てた要求の数ではない（起きたかどうかを見る）。
- 数の系列は、その `event_id` の行が初めて来たときにでき、Fluent Bit を起動し直すと消えて 0 から数え直す。まれに起きる `event_id` の警告は、`increase()` に加えて「5 分（10 分）前にはなかった系列」も見る（Prometheus が 5 分を超えて口を取れなかった後に戻ると、起きていなくても 1 回知らせることがある。そのときは `KpiScrapeFailed` も出ている）。
- 遅延はログに 1 回ごとの時間がないので、外形監視の時間（`aka_probe_duration_seconds`）と、規模の試験の負荷の道具で見る。

置き方（data の例。mgmt は `/opt/aka-provisioner/.env` と `compose.mgmt.yaml`）:

```bash
deploy/bin/render "$INV" "$WORK/out"
deploy/bin/push-host "$WORK/out" data files nft   # /opt/aka-node/metrics/ と、監視ノードからの 2021 の規則（60 秒の内に aka-nft-confirm）
ssh aka-data   # /opt/aka-radius/deployments/.env に、env-hints.txt の AKA_METRICS_ADDR と、COMPOSE_FILE の最後に :/opt/aka-node/metrics/compose.data.yaml を足す
cd /opt/aka-radius/deployments && docker compose up -d --no-build fluent-bit   # Fluent Bit だけを作り直す（ほかのコンテナは変わらない）
deploy/bin/push-host "$WORK/out" mon files monitor  # 取り先 fluent-bit、規則、ダッシュボード
```

- Fluent Bit を作り直す数秒の間、各コンテナのログは Docker のログドライバーがためる（`fluentd-async`）。
- 警告（`deploy/monitor/prometheus/rules.yml` の `aka-kpi`）: 取得先の遮断器が開いた（`AuthSourceCircuitOpen`、critical）、取得先の一時的な誤りか契約に合わない応答が 10 分続く（`AuthSourceErrors`）、RADIUS の過負荷（`RadiusOverload`）、エッジへの反映の失敗か反映し直しの止まり（`EdgeApplyFailed`）、数の口を 5 分取れない（`KpiScrapeFailed`）。拒否の率・Accounting の誤り・課金の締めの失敗は警告にしない（ダッシュボードで見る）。
- 規則を変えたら、手元で試験を流す: `docker run --rm -v "$PWD/deploy:/d:ro" --entrypoint promtool prom/prometheus:v3.15.1 test rules /d/monitor-tests/rules_test.yml`

## 10. バックアップとログの取得

- 各ノードの `backup.sh`（毎日 2:30。aka-ossbss の定期の処理 3:00〜6:00 を避ける）が `/srv/aka-pull/backups/<日付>/` に置く。ノードには 3 日分。RPO は 24 時間、RTO は 4 時間（S5-14）。

| ノード | 取るもの |
|---|---|
| データ面 | aka-radius の Valkey（`backup-valkey.sh`）と `.env`・`sources/`・`certs/admin/`・ピン、aka-vecgen の Valkey と `.env`・ピン |
| 管理面 | aka-provisioner の Valkey と `.env`・`downstreams/`・ピン、aka-ossbss の DB（`backup-db.sh`）と `.env`・`certs/`、radsec-ca の DB（`backup`）と `.env`・ピン |
| エッジ | `radsec-edge backup -out` で DB の写し（`data/backup.db`）を作り、`/var/lib/radsec-edge/data` を動いている DB のファイルを除いて写す（radsec-edge を止めない。段階 6-0 の U6-10。前は止めて写していたので、管理API が約 1 秒止まり、起動のときに全テナントに CRL の読み直しの SIGHUP が出ていた）。`.env`・ピン |
| 監視 | `/opt/aka-monitor` の設定 |

- **KEK と Tunnel のトークンは入れない**（別に保管する。§12）。一括投入の後は手でも取る（`sudo /usr/local/lib/aka/backup.sh`）。データ面を戻すと、最後のバックアップの後の一括投入は失われる（鍵は aka-vecgen にしかない）。
- 同じスクリプトが、ログと監査ログの圧縮した前の日までのもの（logrotate の `*.gz`、監査ログの `audit-*.jsonl.gz`）を `/srv/aka-pull/logs/<名前>/` に写す（ノードの 14 日分と同じ）。対象は `/etc/aka/export.list`。
- ops-pc が毎日取りに行く（§11）。各ノードの `pull` は `rrsync -ro /srv/aka-pull` だけを動かせる（読むことしかできない）。**5-1 の確認事項 D13 の「ACL で読み取りだけを与える」は、各ノードのファイルの作り方（600 で作るもの）に左右されるので、root が `/srv/aka-pull` に写す形に改めた。**
- logrotate の設定は各ノードの運用ガイドの例のまま（`deploy/host/logrotate/`）。

## 11. ops-pc（監視用の PC の役）

運用者の側に置く PC の上のコンテナで、役は 3 つ（S5-13・D14）。VPS の側ではなく、運用者の側のネットワークの内側（NAT の内側でよい）に置く。

- **運用の入口**: `wg-ops` に入る、ノード以外のただ 1 つの相手。作業の SSH と監視の画面（§9.1）は、ops-pc → 監視ノード（踏み台）→ 各ノードの順に通る。
- **バックアップの持ち出し**: 毎朝、各ノードの `/srv/aka-pull` を読み取り専用で取り、30 日持つ（§10）。
- **ログと監査ログの保管**: 同じ取得で取り、3 か月持つ（概要 §13。ノードの上は 14 日）。

数値を集めることと警告は監視ノードの仕事で、ops-pc が止まっていても Slack への通知は届く（ops-pc が止まると、監視ノードの `WireGuardHandshakeStale` が出る）。

段階 5 からの検証の環境では検証機の 2 台目の `~/aka-work/ops-pc` に置いている。別の PC（商用では社内の業務用の PC）へ移す手順は §11.1。

**置く PC の前提**（確認事項 OP6）:

| 項目 | 内容 |
|---|---|
| OS と Docker | Linux（Debian 13 で確かめている）に docker-ce と compose の plugin。`/dev/net/tun` が要る。ホストに WireGuard や rsync は入れない（コンテナの中の wireguard-go で `wg-ops` に入る） |
| ネットワーク | 外向きの UDP 51821（監視ノードの公開のアドレス）と、外向きの HTTPS（Slack の webhook、作業もこの PC でするなら GitHub・Docker Hub・apt）。受ける口は要らず、固定のアドレスも要らない。ops-pc が監視ノードへつなぎに行き、25 秒ごとの keepalive で NAT の対応を保つ |
| 動かし続ける | スリープしない設定にし、電源が戻ったら自動で起動する（BIOS）。コンテナは `restart: unless-stopped`、Docker は起動のときに上がる |
| ディスクの暗号化 | `data/` に生の IMSI の入ったログ（決定事項 26）、各ノードの `.env` の写し（DB のパスワード、RADIUS の共有シークレット）、DB と Valkey のバックアップが入り、`state/` に WireGuard と pull の秘密鍵が入る（KEK は入らない。§12）。ディスク全体を暗号化し（LUKS）、**起動のたびにパスフレーズを打って開ける**（確認事項 OP9。TPM で自動で開ける形は、ディスクだけを抜かれたときは守るが、PC ごと持ち去られたときは守らないので採らない）。代わりに、停電や再起動の後は人がその場でパスフレーズを打つまで ops-pc が止まる。その間は運用の入口と毎朝の取得がなく、監視ノードの `WireGuardHandshakeStale` が Slack に出る（VPS の動きと警告は止まらない。ノードの上にバックアップ 3 日分とログ 14 日分があるので、その内に戻せば取りこぼさない）。自動のセキュリティ更新は自動では再起動させず、再起動は人のいるときに行う。パスフレーズは運用者のパスワード管理に置く |
| ユーザーと更新 | ops-pc 用のユーザー（docker のグループ）を分け、PC への SSH は鍵だけにする。自動のセキュリティ更新（unattended-upgrades）と時刻合わせ |
| 容量 | 21 万回線の試験の環境で 24 日分が約 3 GB（大半はデータ面のバックアップ）。数十 GB あれば足りる |
| 遠隔の操作 | 作業の PC（文書やコードを編集する PC）から、この PC へ SSH で入れること。同じ LAN の中か、VPN（Tailscale など）の中だけで受ける。ディスクのパスフレーズは VPN がつながる前に要るので、この PC の前で打つ（遠隔では開けられない） |

**作業のものの置き場所**（作業の PC と ops-pc の PC を分けるとき。確認事項 OP11）: VPS に届くもの（作業用の SSH の鍵、`inventory.env` と描き出し、KEK の写し、外形監視の材料）は **ops-pc の PC に置く**。作業の PC にはリポジトリ（文書とコードの編集）だけを置き、配置のコマンドは `ssh <ops-pc の PC> '…'` で ops-pc の PC の上で動かす（ops-pc の PC に本リポジトリの写しを置く。入り方は `OPS_PC_PROXY="docker exec -i ops-pc nc -N %h %p"`）。持ち歩く PC を失っても、VPN からその PC を外して ops-pc の PC に登録した SSH の鍵を消せば済み、VPS の側の鍵を入れ替えなくてよい。イメージの束（§7）は作業の PC で取って ops-pc の PC に送るか、ops-pc の PC で取る。検証の環境は、鍵と設定も作業の PC に置く前の形のまま（`ssh <ops-pc の PC> docker exec …` を経由する）。

**立てる**:

```bash
cd ~/aka-work/ops-pc && docker compose up -d --build && docker compose logs ops-pc
```

1. `deploy/ops-pc/` を `~/aka-work/ops-pc` に置いて起動する。初めの起動で鍵を作り、`WGOPS_PUB_pc` と `PULL_SSH_KEY` を出す（秘密鍵は `state/` から出さない）。`inventory.env` に貼って描き直し、監視ノードに `files wg nft`、ほかのノードに `files` を配る（最初の導入では §3・§4 の流れの中で配る）。
2. 描き出した `out/ops-pc/` の `wg-ops.conf`・`ssh_config`・`nodes.list` を `state/` に置き、`docker compose restart`。`docker exec ops-pc wg show wg-ops` の `latest handshake` で、つながったことを確かめる。
3. 毎日の取得は PC のユーザーの crontab から（バックアップの後）:

   ```
   30 5 * * * docker exec ops-pc /usr/local/bin/pull.sh >> $HOME/aka-work/ops-pc/pull.log 2>&1
   ```

4. 取得の失敗を Slack に知らせるには、`state/slack-webhook`（600）に webhook の URL を 1 行で置く（監視ノードの Alertmanager と同じもの。§9.3。置かなければ知らせない。確認事項 OP5）。知らせるのは 2 つ: 取れなかったノードがあったとき（`pull.sh`。ノードの名前つき）と、取得そのものが 26 時間動いていないとき（crontab の入れ忘れなど。1 日に 1 回）。PC ごと止まったときは Slack に送れないので、監視ノードの `WireGuardHandshakeStale` で気づく。

- ログと監査ログは 3 か月（概要 §13）、バックアップは 30 日持つ（`data/<ノード>/`）。取ったものは `data/` の持ち主（PC のユーザー）のものにし、本人だけが読める（`.env` の写しなど秘密の値を含む）。生の IMSI がログに入る（決定事項 26）ので、`data/` は PC の外に出さない。
- 手元の SSH は `ssh <ops-pc の PC> docker exec -i ops-pc nc -N <監視ノード> 22` を経由する（`out/ssh_config` の `aka-mon`）。作業も ops-pc の PC の上でするときは、`inventory.env` に `OPS_PC_PROXY="docker exec -i ops-pc nc -N %h %p"` と書いて SSH を挟まない。`-N`（入力の終わりで接続を閉じる）がないと、SSH を終えても `docker exec` の中の `nc` が残り、監視ノードとその先のセッションが溜まる（2026-11-11 に監視ノードに 211 本たまり、空きメモリーが 632 MiB まで減った。確認事項 T5-14）。各ノードの sshd は相手の消えた接続を約 2 分で切る（`ClientAliveInterval 30`・`ClientAliveCountMax 4`）。
- ops-pc は 60 秒ごとに監視ノードとの最後のハンドシェイクを見て、3 分より古ければ `wg-ops` を張り直す（2026-11-11 に返事がないまま止まり、作り直しで戻った。手元の回線のルーターの NAT の対応が切れたと見ている。確認事項 T5-16）。

### 11.1 ops-pc を別の PC へ移す

ops-pc は入口なので、入れ替えの途中で入口がなくならない順に進める。**新しい PC を 2 台目として足し、確かめてから、古い側を外す**（確認事項 OP1〜OP3）。鍵は写さず、新しい PC で作り直す（古い PC にあった秘密鍵を持ち込まない）。作業の PC も新しい側へ寄せるときは、作業ユーザー `aka` の鍵も同じ流れで入れ替える。

- `inventory.env` の `OPS_PCS` に 2 台まで並べられる（既定は `pc` の 1 台）。2 台目の名前は `pc2`、`wg-ops` のアドレスは `OPS_pc2`（例 10.82.0.101）。監視ノードの WireGuard の相手、nftables と sshd の送信元、各ノードの `pull` の鍵が 2 台分になる。
- 作業ユーザー `aka` の鍵は、`files` の段が各ノードの `/home/aka/.ssh/authorized_keys` を `ADMIN_SSH_KEY`（と、入れ替えの間だけ並べる `ADMIN_SSH_KEY_2`）で置き直す。どの行も鍵の形のときだけ置き換え、違えば今の鍵のまま残す。
- `wg` の段は、動いている WireGuard で変わったのが相手（`[Peer]`）だけなら、インターフェースを置き直さずに相手の足し引きだけを当てる（`wg syncconf`）。ほかの相手とのつながりは切れないので、監視ノードに 2 台目を足しても外しても、各ノードへの SSH と数値の取得は止まらない。nftables の段は、いつものとおり 60 秒の内に `aka-nft-confirm`。

**足す**（古い作業の PC から。今の入口のまま）:

1. 新しい PC（前提は §11 の表）で、作業用の SSH の鍵を作り、ops-pc を名前 `pc2` で起動する。作業用の鍵にはパスフレーズを付けない（確認事項 OP10。台本と自動の作業が止まらないため）。鍵のファイルは PC のディスクの暗号化と利用者の権限（600）で守る。この鍵は `wg-ops` の中の ops-pc のアドレスからしか使えない（各ノードの SSH は nftables で絞ってある）ので、鍵のファイルだけが外に出ても、ops-pc の WireGuard の秘密鍵がなければ入れない。

   ```bash
   ssh-keygen -t ed25519 -C aka-mvp -f ~/.ssh/aka_mvp_ed25519
   cd ~/aka-work/ops-pc && echo OPS_PC_NAME=pc2 > .env && docker compose up -d --build && docker compose logs ops-pc
   ```

2. 古い作業の PC の `inventory.env` に足して描き直す。

   ```
   OPS_PCS="pc pc2"
   OPS_pc2=10.82.0.101
   WGOPS_PUB_pc2=<新しい ops-pc が出した値>
   PULL_SSH_KEY_pc2="<同>"
   ADMIN_SSH_KEY_2="<新しい PC の ~/.ssh/aka_mvp_ed25519.pub>"
   ```

   ```bash
   deploy/bin/render "$WORK/inventory.env" "$WORK/out"
   deploy/bin/push-host "$WORK/out" mon files wg nft && ssh aka-mon sudo aka-nft-confirm
   for n in data mgmt edge-01 edge-02; do deploy/bin/push-host "$WORK/out" "$n" files; done
   ```

3. `out/ops-pc2/` の 3 ファイルを新しい PC の `~/aka-work/ops-pc/state/` に置き、`docker compose restart`。`docker exec ops-pc wg show wg-ops` にハンドシェイクが出れば、新しい PC のネットワークから監視ノードへ届いている。**出なければ、外向きの UDP 51821 が止められている。古い側はそのまま動いているので、直してからやり直せる。**

**確かめる**（新しい PC で）:

4. 新しい PC に作業のディレクトリを作る。本リポジトリを取り出し、古い作業の PC の `inventory.env` を写して、入り方と鍵を自分のものに書き換えて描き出す。`~/.ssh/config` の先頭に `Include <作業>/out/ssh_config`。

   ```
   OPS_PC_PROXY="docker exec -i ops-pc nc -N %h %p"
   ADMIN_SSH_IDENTITY=~/.ssh/aka_mvp_ed25519
   ```

   ```bash
   for n in mon data mgmt edge-01 edge-02; do ssh aka-$n hostname; done       # 5 台に入れる
   docker exec ops-pc /usr/local/bin/pull.sh                                  # 5 台とも ok
   ssh -L 3000:10.82.0.1:3000 -N aka-mon                                      # 監視の画面（§9.1）
   ```

   別の PC のブラウザーで監視の画面を見るときは、その PC から新しい PC へ SSH のポート転送を重ねる（`ssh -L 3000:localhost:3000 <新しい PC>`）。

5. `state/slack-webhook` を置き（§11 の 4）、crontab に毎朝の取得を足す。手元だけにある秘密の値（KEK の写し `keks/*.kek.gpg`、外形監視の `probe/`。§12）も、新しい PC の作業のディレクトリに写す。
6. 古い PC の `data/` を新しい PC の `data/` に写す（ノードの上のログは 14 日分なので、それより前のログは古い PC にしかない）。2 台が直接つながらなければ、暗号化した媒体で運ぶか、古い PC を 3 か月残して自然に入れ替える。

   ```bash
   rsync -a ~/aka-work/ops-pc/data/ <新しい PC>:aka-work/ops-pc/data/
   ```

**外す**（新しい PC から。数日並べて、朝の取得が新しい側で続けて成功してから）:

7. 新しい PC の `inventory.env` を 1 台に戻し、作業ユーザーの鍵も新しいものだけにして、描き直して配る。先に VPS の側から外す（古い ops-pc を先に止めると `WireGuardHandshakeStale` が出る）。

   ```
   OPS_PCS="pc2"
   ADMIN_SSH_KEY="<新しい PC の公開鍵>"     # ADMIN_SSH_KEY_2 の行は消す
   ```

   ```bash
   deploy/bin/render "$WORK/inventory.env" "$WORK/out"
   deploy/bin/push-host "$WORK/out" mon files wg nft && ssh aka-mon sudo aka-nft-confirm
   for n in data mgmt edge-01 edge-02; do deploy/bin/push-host "$WORK/out" "$n" files; done
   ```

8. 古い PC で ops-pc を止め（`docker compose down`）、crontab の行を消し、`state/`（秘密鍵）と `data/`（写した後）を消す。古い作業の PC の作業用の SSH の鍵と作業のディレクトリ（`inventory.env`、`out/`、KEK の写し）も消す。
9. 名前は `pc2` のままでよい（`pc` に戻さない）。2 台目を外さずに予備の入口として残すこともできる（そのときは 2 台とも毎朝取りに行く）。

この流れはリハーサル（`verify/deploy-rehearsal/` の `move` の段）で確かめる。

### 11.2 古い側と新しい側が直接つながらないとき

古い作業の PC と新しい PC が互いに届かない（別の拠点にあり、作業する人や道具も別）ときは、§11.1 を 2 か所に分けて進める。人が運ぶのは公開鍵の 3 行だけにし、ほかは監視ノードを受け渡しの場所にする。

| 順 | どちらで | すること |
|---|---|---|
| 1 | 古い側 | 新しい ops-pc の `wg-ops` の設定を先に描き出す（`out/ops-pc2/` の 3 ファイル。新しい側の公開鍵がなくても作れる。中身は監視ノードの公開のアドレスと公開鍵で、秘密鍵は入らない）。**別の `inventory.env` の写しと別の出力のディレクトリで描き出す**（`OPS_PCS="pc pc2"` と `OPS_pc2` を足した写し。公開鍵のそろっていない設定をノードに配らない）。新しい側へ持って行く |
| 2 | 新しい側 | PC を整え（§11 の前提）、3 ファイルを `state/` に置いて ops-pc を名前 `pc2` で起動し、作業用の SSH の鍵を作る（§11.1 の 1）。出た `WGOPS_PUB_pc2`・`PULL_SSH_KEY_pc2` と作業用の公開鍵の 3 行を古い側へ返す（公開鍵なので、運び方は選ばない）。この時点ではハンドシェイクは出ない |
| 3 | 古い側 | 3 行を `inventory.env` に足して配る（§11.1 の 2）。配り終えると、新しい ops-pc は自分でつながる。続けて、新しい側に要るもの（`inventory.env`、KEK の写し `keks/*.kek.gpg`、外形監視の材料、手元の記録）を監視ノードの受け渡しの場所に置く |
| 4 | 新しい側 | ハンドシェイクを確かめ、監視ノードから受け取って消す。作業のディレクトリを作って確かめる（§11.1 の 4〜5）。古い PC の `data/` が要るなら、同じ場所を経由して受け取る |
| 5 | 新しい側 | 数日並べてから、古い側を外す（§11.1 の 7） |
| 6 | 古い側 | 入れなくなったことを確かめて片付ける（§11.1 の 8） |

受け渡しの場所は、監視ノードの作業ユーザーのホームの下に作る（本人だけが読める）。置くのは一時だけで、受け取った側が消す。

```bash
ssh aka-mon 'install -d -m 700 ~/handoff' && scp <渡すもの> aka-mon:handoff/     # 古い側
scp -r aka-mon:handoff ~/ && ssh aka-mon 'rm -rf ~/handoff'                       # 新しい側（受け取ったら消す）
```

順 3 で古い側が配るまで、新しい側は VPS に何も届かない。順 5 より前は、新しい側は VPS に読むだけの確かめと取得だけをし、設定を配らない（`inventory.env` を持つ側が 2 つになるので、配る側を 1 つに決めておく。順 4 で受け取った後は新しい側が配る）。

## 12. 秘密の値の一覧

| 秘密の値 | 置き場所 | 作り方 | 毎日のバックアップ | 別の保管（段階 5） | 失ったとき |
|---|---|---|---|---|---|
| aka-vecgen の KEK | データ面 `/opt/aka-vecgen/secrets/kek` | 運用ガイド 2 章 | 入れない | ops-pc の `state/` の外、手元で暗号化して保管 | 全加入者の鍵を登録し直す |
| aka-ossbss の KEK（一括投入の待ちのファイル、v1.1.0 から利用者の確認コードの秘密の値） | 管理面 `/opt/aka-ossbss/secrets/kek` | 同 | 入れない | 同 | 待ちのジョブが消える。顧客の入口を開いていれば、パスワード＋確認コードだけの利用者は招待のやり直し（aka-ossbss の運用ガイド 6.4） |
| radsec-ca の KEK | 管理面 `/opt/radsec-ca/secrets/kek` | 同 | 入れない | 同 | 全 CA を作り直す（全 AP の証明書の出し直し） |
| Cloudflare Tunnel のトークン | 管理面 `/opt/aka-ossbss/secrets/tunnel-token` | Cloudflare のダッシュボード | 入れない | Cloudflare から取り直せる | 取り直す |
| 管理用 mTLS の鍵（aka-provisioner・aka-ossbss のクライアント証明書、各ノードのサーバー証明書） | 各ノード（`downstreams/`、`certs/`、各 DB と Valkey） | 各運用ガイド | 入る | — | 作り直してピンと登録簿を入れ替える |
| ピンのファイル | 各ノードの `secrets/admin-clients` | 同 | 入る | — | 書き直す |
| Valkey・PostgreSQL のパスワード、RADIUS の共有シークレット | 各 `.env`、aka-radius の Valkey | 同 | 入る | — | 書き直して作り直す |
| WireGuard の秘密鍵 | 各ノード `/etc/wireguard/*.key`、ops-pc の `state/` | `bootstrap.sh` | 入れない | 要らない（作り直して公開鍵を配り直す） | 作り直して `inventory.env` を描き直す |
| SSH の鍵（作業ユーザー、pull） | 手元 `~/.ssh/aka_mvp_ed25519`、ops-pc の `state/` | §3、§11 | — | 手元 | 作り直して各ノードに配り直す（`inventory.env` に書いて `files` の段。§11.1。入れなくなっていれば事業者のコンソールから） |
| KAGOYA のログイン用認証キー、コンソールのパスワード | ユーザーの手元 | コントロールパネル | — | ユーザー | コントロールパネルで作り直す |
| Grafana の admin のパスワード、Slack の webhook | 監視 `/opt/aka-monitor/secrets/`。webhook は ops-pc の `state/slack-webhook` にも（§11） | §9 | 入れない | ユーザー（Slack）| 作り直す |
| 外形監視の IMSI の鍵、AP の鍵 | 監視 `/opt/aka-probe/` | §9.4 | 入れない | — | 登録し直す |

- KEK の写し（手元の `~/aka-deploy/keks/`。導入のときに取る）は、手元で暗号化して保管する。パスフレーズはパスワード管理に置き、復号できることを確かめてから平文を消す。パスフレーズを打つので、運用者が手元の端末で動かす（段階 5 の締め R5-8）。

```bash
cd ~/aka-deploy/keks
for f in *.kek; do gpg --symmetric --cipher-algo AES256 --output "$f.gpg" "$f"; done   # パスフレーズをきかれる（gpg-agent が覚えていれば 2 つ目からはきかれない）
for f in *.kek; do gpg --quiet --decrypt "$f.gpg" | cmp - "$f" && echo "$f: 復号できた"; done
shred -u *.kek   # 3 つとも「復号できた」と出てから
```

- 本番の保管先と担当は、顧客を収容する前に作り直すときに決める（S5-2・S5-17）。

## 13. VPS を 1 台失ったとき

共通の流れ: 新しいインスタンスを作る（[deployment-console.md](deployment-console.md)）→ `inventory.env` の公開のアドレスを改める → §3 の bootstrap（WireGuard の鍵は新しくなる）→ 公開鍵を貼って全ノードに `files wg nft` を送り直す（つなぐ相手の公開鍵とアドレスが変わるため）→ §5〜§7 → ノードごとに下のとおり戻す。

| 失ったノード | 戻し方 | 失われるもの |
|---|---|---|
| データ面 | KEK を置き、各運用ガイドの戻し方で Valkey（aka-radius・aka-vecgen）を戻す。ファイルの写し（`sources/`、証明書、ピン）を戻す。aka-provisioner の登録簿のフィンガープリントは、証明書を戻せば変わらない。SQN は再同期で戻る（概要 §15） | 最後のバックアップの後の加入者の変更（aka-ossbss の突き合わせが台帳に合わせて直す。鍵は一括投入をし直す）、利用の集計とセッション |
| 管理面 | KEK を置き、aka-ossbss の DB（`restore-db.sh`。戻した後の手順は aka-ossbss の運用ガイド 11 章）、radsec-ca の DB、aka-provisioner のファイル。Tunnel のトークンを置く | 最後のバックアップの後の画面の操作、発行した証明書の記録（エッジにある証明書は動き続ける） |
| エッジ | radsec-edge の運用ガイド 10.8（`data` を戻すか、失ったまま中央から作り直す）。新しい公開のアドレスを DNS の A レコードに書く（ユーザー） | 戻す間、そのエッジの AP はもう 1 台につなぐ |
| 監視 | §9 を置き直す | 監視の 30 日の記録（ログとバックアップは ops-pc にある） |

## 14. エッジを足す

aka-ossbss の運用ガイド 14.3 の順に、本書の手順を当てる。

1. ユーザーがインスタンスを作る（最初の導入の間はエッジのセキュリティグループを付け、テナントを置く前に外す。K1）。
2. `inventory.env` の `EDGES` に `edge-03` を足し、`PUB_edge_03`・`SVC_edge_03`（10.81.0.13）・`OPS_edge_03`（10.82.0.13）を書く。§3 の bootstrap、公開鍵を貼って描き直す。
3. **データ面・管理面・監視にも `files wg nft` を送る**（`wg-svc` と `wg-ops` のピア、nftables の `svc_edges` が増えるため）。続けて新しいエッジに §4〜§8.3。
4. 監視ノードの `prometheus.yml` も描き直したものに置き換わる（`push-host … mon files monitor`）。

エッジの容量（4 GB のエッジ）は、上限 150 テナント（`EDGE_TENANT_CAPACITY`・台帳の容量）のまま、**140 テナントを超えたら次のエッジ（2 台）の準備に入る**（確認事項 T5-25）。段階 5 の試験では、150 テナント・AP の接続 740 本の定常で使用量が約 2.9 GiB と、目安の 2.8 GiB（4 GB の 70%）を少し超えた。1 テナントは約 13 MiB（containerd-shim と radsecproxy）、AP の接続 1 本は約 0.2 MiB で、140 テナントなら AP 740 本でも約 2.77 GiB の見込み。テナントの作成と配置はシステム管理者と運用担当だけが行うが、AP は顧客（テナント管理者）も足せるので、使用量を監視の `EdgeMemoryHigh`（§9.2）で見る。出たら、そのエッジに新しいテナントを置かず、次のエッジを用意する。

## 15. 確かめたことと残したこと

- 5-1（検証機のリハーサル。`verify/deploy-rehearsal/README.md`）: 描き出し、nftables の文法、WireGuard の 2 本の網（wireguard-go）、規則の許すものと断るもの、監視ノードを踏み台にした SSH、`pull` の rrsync、ops-pc の取得、監視の compose と警告の規則、Slack への通知の形（偽の受け口）。
- 5-1 では確かめていないもの（5-3〜5-6 で VPS の上で確かめる）: systemd の単位の実際の起動の順、docker-ce の導入、各ノードの導入（段階 4 までと同じ運用ガイド）、KAGOYA のセキュリティグループが外向きの通信への応答を通すか（K2。ポートの範囲は書けないとユーザーが確かめた）、インターネット越しの AP と実際の送信元のアドレス、外形監視、Slack の本物の webhook。
- 5-3〜5-6（VPS の上。概要 §18.12・§20.5、`verify/stage5/README.md`）: 最初の導入と閉じ方（K1〜K3）、systemd の単位の起動の順（nftables → WireGuard → docker）、各ノードの導入、下流 5 つへの接続、Tunnel と公開のホスト名、外形監視、Slack への通知（[発生]・[解消]）、毎日のバックアップと ops-pc の取得、データ面と管理面を写しから戻す練習、インターネット越しの AP と実際の送信元のアドレス、エッジ 1 台に 150 テナントの長い時間の試験、`systemctl restart docker` と docker-ce・containerd.io の更新（live-restore で接続が続き、更新ではエッジの agent が約 1 分で作り直される）。
- 5-6 で直したもの: SSH のセッションの溜まり（`ClientAlive*` と `nc -N`。T5-14）、HUP を受けたコンテナを起動のときに起こす `aka-compose-up.service`（T5-15）、ops-pc の WireGuard の見張り（T5-16）、containerd.io の固定（T5-24）、監視の段で規則が変わったら Prometheus・Alertmanager を再起動する、エッジの使用量の警告 `EdgeMemoryHigh` と容量の目安（§14。T5-25）。
- 6-0（VPS の上。概要 §18.14）: エッジを 1 台ずつ上げてもテナントのコンテナが作り直されないこと、古いテナントを aka-ossbss で選んで今の形に反映し直し、前の形に戻せること（§8.4）、エッジのバックアップを radsec-edge を止めずに取れること（§10）。
- 6-1（VPS の上と CI。概要 §18.14）: データ面・管理面の Fluent Bit がログの `event_id` を数え、Prometheus が取り、外形監視の認証が数えられること、警告の規則（promtool の試験）、ダッシュボード（§9.5）。CI で束を作り、artifact を取って `SHA256SUMS` で確かめられること（§7）。
- ops-pc を移す準備（2026-12。確認事項 OP1〜OP6。リハーサルの `move` の段で確かめた。VPS と実物の PC にはまだ当てていない）: ops-pc を 2 台まで並べる描き出し、作業ユーザーの鍵を `files` の段で置き直す、`wg` の段が動いている WireGuard には相手の足し引きだけを当てる（§4.1）、取得の失敗と取得が動いていないことの Slack への知らせ、移す手順（§11.1）と置く PC の前提（§11）。今の ops-pc（検証機の 2 台目）には、2026-12-04 に新しいイメージと `state/slack-webhook` を入れた（VPS の側は変えていない。入れ替えの後、手元から各ノードに入れ、手の取得が 5 台とも通り、試しの知らせが Slack に届く形で送れた）。ミニPC のディスクは起動のたびにパスフレーズで開け（OP9）、作業用の SSH の鍵はパスフレーズなしにする（OP10）。
- 残したもの（段階 6）: 各ノードの運用ガイドへの注記（HUP、Docker の更新での agent）、顧客を収容する前の作り直し（S5-2）。
