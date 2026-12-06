# hostapd を相手にした、端末の素の動きの基準取り

hostapd 2.12 の内蔵の RADIUS 認証サーバー（EAP-AKA / EAP-AKA'）と hlr_auc_gw（Milenage）を EAP サーバーにして、実機が仮名と再認証 ID をどう使うかを取るラボです。aka-radius の実装とは独立で、端末の素の動きの基準になります。

- 置き場所: 検証機の作業ディレクトリ（Docker が要る。ビルドの道具は要らない）。
- 受ける口: AP からの UDP の認証（1812）と Accounting（1813）だけ。`site.env` の `HLAB_BIND` のアドレスで受け、hostapd は `HLAB_CLIENT`（AP のアドレス）からの要求にだけ応えます。
- 終わったら `down` と `clean` で片付けます。

## ファイル

| ファイル | 内容 |
|---|---|
| `Dockerfile`、`hostapd.build.config` | hostap（`hostap_2_12`）を取得して hostapd と hlr_auc_gw をビルドする。eapaka_test の `interop/hostapd` の設定に、SQLite（仮名と再認証の文脈を持つ）とデバッグのファイル出力を足した |
| `hlab.sh` | ラボの起動と場面の切り替え（置いた場所で動かす） |
| `ids.py` | hostapd のデバッグのログから、認証 1 回ごとの ID の流れを 1 行ずつ出す |

## 使い方

手元でイメージを作って検証機に送り、台本を置きます。

```bash
docker build -t hostapd-lab:2.12 .
```

```bash
docker save hostapd-lab:2.12 | gzip | ssh <検証機> 'gunzip | docker load'
```

検証機の作業ディレクトリで:

1. `./hlab.sh init` … ディレクトリ、共有シークレット（`conf/secret`）、`secret/milenage_db` のひな形を作る。
2. `site.env` に `HLAB_BIND`（受けるアドレス）と `HLAB_CLIENT`（AP のアドレス。例 `192.0.2.10/32`）を書く。
3. `secret/milenage_db` に SIM の `IMSI Ki OPc AMF SQN` を 1 行ずつ書く（端末で直接。600）。`./hlab.sh milenage-check` は鍵の値を出さずに行の形だけを確かめる。
4. `./hlab.sh up` … 4 つのコンテナを起動する（公開のポートを持つ入れ物、hlr_auc_gw、hostapd、tcpdump）。
5. AP の RADIUS のサーバーに、受けるアドレス・ポート 1812（Accounting は 1813）・`conf/secret` の値を入れる。

| 段 | すること |
|---|---|
| `set MODE <n>` | `eap_sim_id` を変えて hostapd を入れ替える。0 どちらも渡さない、1 仮名だけ、2 再認証 ID だけ、3 両方。4〜7 は 0〜3 に加えて、EAP-Response/Identity をそのまま使い AKA-Identity の往復を省く |
| `set LIMIT <n>` | フル認証 1 回の後に許す高速再認証の回数（`eap_sim_aka_fast_reauth_limit`） |
| `set ST <秒>` | Access-Accept に Session-Timeout を付ける（0 は付けない） |
| `set RESULT_IND <0\|1>` | AT_RESULT_IND を使うか |
| `restart` | hostapd だけを入れ替える（hlr_auc_gw の SQN と tcpdump はそのまま） |
| `restart-hlr` | `milenage_db` を書き換えた後に（SQN はファイルの値から数え直す） |
| `db` | 今の仮名と再認証 ID（鍵は出さない） |
| `drop reauth\|pseudonym\|all` | 再認証の文脈・仮名を消す（hostapd は動いたまま。次の認証から効く） |
| `mark <文>` | 場面の区切りを記録する |
| `ids [--since HH:MM] [--full]` | 認証ごとの ID の流れ。永続 ID は先頭 7 桁より後を伏せる（`--full` でそのまま） |
| `down`、`clean` | 止める／鍵・仮名の DB・設定を消す（`logs/` と `cap/` は残る。手元へ写してから消す） |

## 場面

| # | 操作 | 見ること |
|---|---|---|
| 1 | `set MODE 1` → つなぐ → Wi-Fi を切って入れ直す | 2 回目の Identity が仮名か |
| 2 | `set MODE 3` → つなぐ → つなぎ直す | 再認証 ID で高速再認証になるか |
| 3 | 2 の後に `drop reauth` → つなぎ直す | AT_FULLAUTH_ID_REQ に仮名で答えるか |
| 4 | `drop all` → つなぎ直す | AT_PERMANENT_ID_REQ に永続 ID を返すか、拒むか |
| 5 | 機内モード、端末の再起動、SIM の抜き差しの後につなぐ | 仮名と再認証 ID が残るか |
| 6 | `set ST 300`、`set LIMIT 3` → つないだまま置く | Session-Timeout ごとに高速再認証が続き、上限でフル認証に戻るか |

## 気をつけること

- `data/hostapd.db` の再認証の表には鍵（MK・K_encr・K_aut）がそのまま入る。`logs/hostapd.log` と `cap/*.pcap` には IMSI と、共有シークレットで包んだ鍵が入る。どれも手元だけに置き、公開しない。
- hostapd が発行する仮名と再認証 ID は「先頭の 1 文字＋小文字の 16 進 20 文字」で realm を付けない。
- hostapd は、知らない再認証 ID や仮名を EAP-Response/Identity で受けると、まず AT_ANY_ID_REQ を送り、同じ ID が返ると AT_FULLAUTH_ID_REQ（仮名なら AT_PERMANENT_ID_REQ）を送る。
- EAP-AKA' のネットワーク名は "WLAN" に固定。
- hlr_auc_gw は起動のたびに `milenage_db` の SQN から数え直す。SIM の SQN が進んでいれば、最初の認証で再同期が 1 回起きる。hostapd だけを入れ替える（`restart`、`set`）分には起きない。
- hostapd を入れ替えると、コンテナの中の PID が同じなので、前の hostapd が残した `run/eap_sim_db_*` のソケットを消してから起動する（残っていると hlr_auc_gw につなげない）。

## 結果（2026-12-06）

端末は 2 つ: Android のスマートフォン（EAP-AKA と EAP-AKA'）と、通信モデムつきの Windows 11 の PC（EAP-AKA だけ。設定に EAP-AKA' の選択肢がない）。AP は 1 台で、平文の RADIUS でこのラボにつないだ。生の記録（ログ、パケット）は手元だけに置き、ここには要約だけを書く。

### 進め方で分かったこと

- Wi-Fi の入れ直しだけでは EAP が起きない。AP が前の認証の鍵を覚えていて、RADIUS には Accounting だけが届く。そこで `set ST 120` にして AP に 2 分ごとに認証し直させ、端末を置いたままで場面 1〜4 と 6 を取った（場面 6 も 300 秒でなく 120 秒）。端末の操作が要ったのは場面 5 だけ。
- Android の端末は、機内モードのまま Wi-Fi だけを入れた状態で取った。

### ID の使い方（2 つの端末で同じだったこと）

| 場面 | 端末の動き |
|---|---|
| 最初の接続 | 永続 ID（realm つき。realm は SIM から端末が作る）。AT_ANY_ID_REQ にも永続 ID |
| 1 仮名だけ発行、認証し直し | 仮名を出す。渡した仮名（realm なし）に端末が realm を付け足す |
| 2 両方を発行、認証し直し | 再認証 ID を出し、高速再認証が通る。再認証 ID は渡したものをそのまま出す（realm を付けない） |
| 3 再認証の文脈だけ消す | AT_ANY_ID_REQ には同じ再認証 ID、AT_FULLAUTH_ID_REQ に仮名（realm つき）で答え、フル認証 |
| 4 仮名も消す | AT_PERMANENT_ID_REQ に永続 ID を返し、フル認証（Windows は既定の設定のとき） |
| 6 再認証の上限 3 | 高速再認証が 3 回続き（counter 1〜3）、次は AT_FULLAUTH_ID_REQ に仮名で答えてフル認証。仮名は高速再認証をまたいで保つ（Android で取った） |

EAP-AKA' でも同じ（Android。ID の先頭は 6・7・8）。AT_RESULT_IND と EAP-Nak は、どちらの端末も送らなかった。

### 端末の操作の後に残るもの

| 操作 | Android | Windows 11 |
|---|---|---|
| Wi-Fi の入れ直し・手でのつなぎ直し（AP の鍵のキャッシュが切れた後） | 仮名で始める（再認証 ID は捨てる） | 仮名で始める（再認証 ID は使わない） |
| 端末の再起動 | 永続 ID に戻る | 再認証 ID で高速再認証が通る（再起動をまたいで文脈を保つ） |
| SIM の抜き差し | 永続 ID に戻る（AP との鍵のキャッシュも捨てる） | 取っていない |
| Wi-Fi のネットワークを削除して登録し直す | 取っていない | 同じ仮名を出す（仮名は消えない） |

### 永続 ID を返さない設定（Windows 11）

Windows の EAP-AKA の設定には「仮の ID を使えるときは、実際の ID をサーバーに返さない」に当たる項目がある（既定はオフ）。オンにすると:

- サーバーが仮名を読めるあいだは、仮名と高速再認証で普通につながる。
- サーバーが仮名を読めないと、AT_PERMANENT_ID_REQ に AKA-Client-Error（コード 0）を返し、サーバーは拒否する。自動のつなぎ直しは 2 回で止まり、その後 7 分は要求が来なかった。
- 手でつなぎ直しても、ネットワークを削除して登録し直しても、同じ仮名を出して同じ結果になる。利用者に見えるのは「ネットワークに接続できませんでした」だけ。
- 項目をオフに戻すと、永続 ID を返してつながる。

サーバーの側の仮名の期限や鍵の入れ替えは、この設定の端末が自分では戻れないことを前提に決める必要がある。

### RADIUS の属性

- Accounting の User-Name は、EAP-Response/Identity の値のまま（永続 ID、realm つきの仮名、realm なしの再認証 ID のどれか）。AKA-Identity の往復で別の ID に落ちても変わらない。サーバーが読めない古い ID のこともあるので、User-Name だけでは加入者を決められない。
- Access-Request にも Acct-Session-Id が入る。

### 取っていないこと

- 「2 分ごとの認証し直し」と「利用者がつなぎ直す」で ID の選び方が同じかは、Wi-Fi の入れ直しの 1 回（Android）と手でのつなぎ直し（Windows）で見ただけ。
- Android で、Session-Timeout の後のつなぎ直しに 10〜70 秒、1 回は約 3 分半かかった（Windows は約 1 秒）。その間 AP から要求は来ていない。原因は調べていない。
- 機内モードを切った状態の Android、Windows の SIM の抜き差し、Windows の高速再認証の上限。
- aka-radius の仮名（大文字と `-`・`_` を含む 23 文字）を端末がそのまま返すか。hostapd の仮名は小文字の 16 進なので、ここでは分からない。
