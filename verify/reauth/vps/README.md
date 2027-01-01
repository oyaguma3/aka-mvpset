# 仮名認証と高速再認証を VPS で使い始め、実機で確かめる（v1.3.0 の VPS の段）

状態: 台本と結果（2026-12-07〜09）。枠 A（データ面の aka-radius の入れ替え。`docs/deployment.md` §8.7）は 2026-12-07、枠 B（使い始めと実機の確かめ。同 §8.8、概要 §18.17 の PR19・VP6〜VP10）は 2026-12-07〜09 に行った。結果は終わりの「結果」。

Chargeable-User-Identity（CUI。v1.6.0 に向けた版）を実機の AP で確かめた分は、終わりの「Chargeable-User-Identity を実機の AP で確かめる」（2026-12-30〜2027-01-01）。

- 端末は 2 種類（Android の端末、通信モデムつきの Windows 11 の PC）。素の動きは別の EAP サーバーを相手に取ってある（[../hostapd/README.md](../hostapd/README.md)）。
- 機種名・SSID・IMSI・アドレス・ドメインは本書と結果に書かない（手元の作業場所にだけ置く）。

## 道具

| もの | 使い方 |
|---|---|
| `../../acceptance/drive.sh` | 受入試験の予行の台本を、テナントの名前を変えて使う。`WORK=<作業場所> TEN=v13 TEN2=v13 STO=120 ../../acceptance/drive.sh <段>`（`TEN2` を同じ名前にすると、付け替え先のテナントを作らない）。使う段: `csr`・`login-start`・`login-pin`・`setup`・`pem`・`tls`・`radius`・`status`・`apply`・`clean` |
| `ids.py` | aka-radius の auth のログから、認証 1 回ごとの ID の流れを 1 行ずつ出す（`trace_id` でまとめる。IMSI は伏せる。外形監視は除く）。`--since` は時刻（`HH:MM`）か日時（`YYYY-MM-DDTHH:MM`。日付をまたぐとき）。成功の行の終わりに、返した CUI の種類と値（`[CUI rotate ~…]`。`none` は返していない）を出す |
| `radius-attrs.py` | データ面で、エッジから aka-radius へ流れる RADIUS（平文の UDP）を読み、CUI（属性 89）と Operator-Name（126）が要求と応答に付いているかを 1 行ずつ出す。読むだけで、共有シークレットは要らない。User-Name は出さない |
| `scenes.sh` | 場面の補助。手元から動かす（`WORK=<作業場所> TEN=<テナント> ./scenes.sh <段>`）。`ids`・`wait`（ID の流れ。ログの切り替えをまたいで読む）、`clear`（文脈を消す。場面 d）、`state`・`timeout`（画面で状態とルールの Session-Timeout を変える）、`api`（管理API を読む）、`acct`・`via`（Accounting と、通ったエッジ）、`vecgen`（aka-vecgen の払い出しの時刻）、`block`・`unblock`・`blocklog`（エッジのテナントのポートを止める・戻す・届いたパケット。場面 h）、`conns`・`tcp`（エッジから見た AP の接続） |
| `ui-session-timeout.js` | `scenes.sh timeout` が使う画面の台本（認可ポリシーの最初のルールの Session-Timeout を書き換える） |

```bash
ssh aka-data 'sudo tail -n 20000 /opt/aka-radius/deployments/logs_on_host/auth.log' | python3 -I ids.py --since 21:00
```

出力の例（値は作りもの）:

```
21:00:01 imsi=440109…0001 tenant=12000 nas=… | Identity / 再認証 ID 4…@… はフル認証へ(no_context) / →フル認証の ID を求めた / 答え[仮名] 2…@… / 仮名 2…@… を読めない(format) / →永続 ID を求めた / 答え[永続] 0440109…0001@… / Challenge(type 23) / 次の仮名 2…(印 1) / 次の再認証 ID 4…@… / ＝フル認証 成功
```

- 最初の EAP-Response/Identity の行には値が出ない（aka-radius のログの作り）。その種類は、続く「仮名 … を受理」「再認証 ID … で高速再認証」「再認証 ID … はフル認証へ」の行で分かる。何も続かずに Challenge へ進んだものは永続 ID で始まった認証。

## 進め方

始める前に、aka-radius の運用ガイド 13.7（読めない仮名と、永続 ID を返さない端末）を読む。夜の処理（2:30〜6:00）は避ける。各段の後に外形監視と警告を見る。

| 順 | すること | 誰が | 確かめること |
|---|---|---|---|
| 1 | 鍵のファイルを作る（鍵の印 1。運用ガイド 13.2 の 1〜3）。`pseudonym-key check` | 運用 | 鍵の数 1、発行に使う印 1。値は画面に出ない |
| 2 | 鍵のファイルの写しを手元に取り、KEK の写しと同じ形で暗号化して保管する（`docs/deployment.md` §12） | 運用（パスフレーズは本人） | 復号して中身が同じ。平文を消す |
| 3 | `.env` に `RADIUS_IDENTITY_ISSUE=pseudonym`、`docker compose up -d --no-build --force-recreate auth acct` | 運用 | auth の起動のログの `identity_issue`、auth と acct の `PSEUDONYM_KEYS_LOADED`、外形監視 |
| 4 | 確かめ用のテナントを作る（RadSec を有効にして 2 台に置く、グループの証明書）。SIM を両側に登録する（鍵の側は本人が画面で。ルールは NAS-Identifier `*`・確かめ用の SSID・Session-Timeout 120） | 運用 | 配置が 2 台とも反映済み、手元からグループの証明書で TLS が通る |
| 5 | AP に証明書・鍵・サーバー CA とテナントのポートを入れる（製品によっては AP の再起動が要る） | AP の持ち主 | エッジのテナントのコンテナに AP の接続 |
| 6 | 場面 a・b（下の表）。**b で仮名が返らなければ、ここで止める** | 端末の持ち主 | `ids.py` |
| 7 | `.env` を `both` にして auth と acct を作り直す。Valkey のメモリー（運用ガイド 13.2 の 5） | 運用 | `identity_issue` が `both` |
| 8 | 場面 c〜h | 端末の持ち主（端末はほぼ置いたまま） | `ids.py`、管理API、ダッシュボード |
| 9 | 任意: Session-Timeout を 3600 に戻して一晩置く | — | 翌朝、高速再認証が続いている。夜の処理 |
| 10 | 片付け: 確かめ用の SIM・グループ・配置・テナントを消す。AP と端末の設定を戻す。発行の設定と鍵のファイルは残す | 運用・持ち主 | エッジからテナントのコンテナが消える、ポートが空く |

Wi-Fi を切って入れ直すだけでは認証（EAP）が起きないことがある（AP が前の認証の鍵を覚えている）。Session-Timeout 120 秒で、端末を置いたまま AP に認証し直させる。

## 場面

| # | 場面 | すること | 見込み（`ids.py` の流れ） |
|---|---|---|---|
| a | ほかの EAP サーバーの仮名と再認証 ID を持ったままの端末（Windows の PC）が最初につなぐ | 端末をつなぐ | 再認証 ID はフル認証へ（発行が `pseudonym` なら `disabled`、`both` なら `no_context`）→ フル認証の ID を求める → 仮名を読めない（`format` など）→ 永続 ID を求める → 永続 ID の答え → フル認証 成功。次の仮名を渡す。再認証 ID に realm が付いていなくても同じ（結果の W1） |
| b | **aka-radius の仮名（大文字と `-`・`_` を含む 23 文字）を端末がそのまま返すか** | 2 台とも、120 秒後の認証し直しを待つ | 「仮名 … を受理(印 1)」→ フル認証 成功。渡した仮名と返った仮名が同じ文字。realm は端末が付ける |
| c | realm つきで渡した再認証 ID で高速再認証 | `both` にした後、フル認証 1 回 → 120 秒後 | 「再認証 ID … で高速再認証(counter 1)」→ 高速再認証 成功。counter が 1 ずつ進む。aka-vecgen の払い出しは増えない |
| d | 文脈を消すと、仮名でフル認証 | データ面で `aka-radius reauth clear -imsi <IMSI> -operator <人>` → 次の認証し直し | 再認証 ID はフル認証へ（`no_context`）→ フル認証の ID を求める → 答え[仮名] → 仮名を受理 → フル認証 成功 |
| e | 加入者を止めると、次の認証し直しで拒否 | 画面で aka-radius の側を止める → 次の認証し直し → 戻す | `AUTH_SUBSCRIBER_INACTIVE`。戻した後はフル認証（文脈は消えている） |
| f | Accounting と利用の集計 | つないだまま数回の認証し直しをはさむ | acct のログの IMSI が決まる（User-Name が仮名でも）。管理API の `/usage` の `authOk`・`reauthOk`、`/status` の `reauthContextCount` |
| g | アプリの数のパネル | 監視ノードの Grafana | 高速再認証の成功、フル認証にした理由、仮名と ID の要求、鍵の印別の受理（`key_indicator` のラベル）|
| h | 別のエッジを通った高速再認証 | 認証の接続のあるエッジのテナントのポートを一時に止める（`scenes.sh block`。15 分で自動で戻る）→ 認証し直し | もう一方のエッジ経由で高速再認証 成功（文脈はエッジに依らない）。切り替わるまでの時間は、止まり方と AP の製品による（結果の「エッジの切り替え」） |

鍵のファイルを失う場面（永続 ID を返さない端末が拒否される）は VPS では行わない（手元の検証環境で確かめた。[../README.md](../README.md) の復旧の R4）。

## 止める基準

- 場面 b で端末が仮名をそのまま返さない（文字が変わる、切れる、返さない）: そこで止め、発行を `none` に戻す（鍵のファイルは残す）。仮名の符号化を確認事項にする。
- 外形監視が 5 分続けて失敗する、auth・acct が healthy にならない: 発行を `none` に戻す。**仮名を渡し始めた後は、前の版には戻さない**（`docs/deployment.md` §8.7）。

## 結果

2026-12-07〜09。VPS は 5 台（データ面・管理面・エッジ 2 台・監視）、AP は 1 台（RadSec。認証と Accounting のサーバーを別々に登録する製品で、エッジへ 2 本つなぐ）、端末は Android のスマートフォン 1 台と通信モデムつきの Windows 11 の PC 1 台（EAP-AKA）。どちらの端末も、先に別の EAP サーバー（hostapd）を相手にした基準取りに使ったもの。

### 使い始め

| 日時 | したこと | 結果 |
|---|---|---|
| 12-07 00:45〜00:57 | 枠 A: データ面の aka-radius の入れ替え（発行の設定は書かない）、監視ノードの eapaka_test、アプリの数の部品 | auth・acct・admin の作り直しは 7 秒で、止まったのは 1 秒未満。外形監視は途切れず、警告なし（`docs/deployment.md` §15） |
| 12-07 22:50 | 鍵のファイル（印 1）を作り、写しを手元で暗号化して保管 | `pseudonym-key check` が通る。平文の写しは残さない |
| 12-07 22:51 | 発行を `pseudonym` にして auth と acct を作り直す | 約 6 秒。auth と acct に `PSEUDONYM_KEYS_LOADED`、外形監視 1・1 |
| 12-07 23:30 | 発行を `both` に | 約 7 秒 |
| 12-08 20:31〜20:36 | W1 の直しの入った aka-radius に入れ替え（`both` のまま） | 作り直し 7 秒。鍵のファイルと高速再認証の文脈は残る。外形監視は途切れず |

### 場面

| # | スマートフォン | PC | 分かったこと |
|---|---|---|---|
| a | — | 直す前は拒否、直した後は合格（12-08） | PC は別の EAP サーバーの再認証 ID を **realm なし**で出した。下の W1 |
| b | 合格（12-07） | 合格（12-08） | aka-radius の仮名（大文字と `-`・`_` を含む 23 文字）を、2 台とも realm を付けてそのまま返す |
| c | 合格 | 合格 | realm つきで渡した再認証 ID をそのまま返し、高速再認証が通る。counter が 1 ずつ進み、aka-vecgen の払い出しは増えない |
| d | 合格 | 合格（場面 b の入口として） | 文脈を消すと `no_context` → フル認証の ID を求める → 仮名で答える → フル認証 |
| e | 合格 | — | 止めると次の認証し直しで `AUTH_SUBSCRIBER_INACTIVE`。戻した後は仮名から始めてフル認証（拒否の後、端末は再認証 ID を出さなかった） |
| f | 合格 | — | Accounting の IMSI が決まる。`/usage` の `authOk`・`reauthOk` がログの回数と合う。`/status` の文脈の数には外形監視の分も入る（外形監視は永続 ID のフル認証だが、`both` ではその加入者にも文脈が 1 つできる） |
| g | 合格（数値） | — | Prometheus に、鍵の印つきの仮名の発行と受理、高速再認証、成功の記録の規則の系列がある。端末が断った要求のラベル（`requested`）は、その出来事が起きなかったので見ていない |
| h | 合格（12-09） | 合格（12-09） | エッジをまたいだ高速再認証が通る。切り替わるまでの時間は下の「エッジの切り替え」 |

そのほか:

- **一晩と 24 時間の期限**（スマートフォン、Session-Timeout 3600）: フル認証の後、1 時間ごとに 23 回続けて高速再認証で通った。フル認証から 24 時間を過ぎた最初の認証し直しは、再認証 ID が `no_context`（文脈は期限で Valkey から消える。`expired` ではない）→ フル認証の ID を求める → 仮名で答える → フル認証。その後はまた counter 1 から高速再認証。この 24 時間の aka-vecgen の払い出しは、フル認証の 1 回だけ。
- **回数の上限**（PC、Session-Timeout 120）: 32 回の高速再認証の後、端末は仮名から始めてフル認証になった（上限に達する回には次の再認証 ID を渡さない）。その後はまた高速再認証。
- スマートフォンは、Session-Timeout で切られてから 5〜40 秒（画面が消えていると数分）でつなぎ直す。PC は約 0.1〜2 秒。

### W1: realm のない仮名・再認証 ID（見つけて直した）

- 見つけたこと: PC は、別の EAP サーバー（再認証 ID を realm なしで渡す）から受け取った再認証 ID を、realm なしのまま最初の Identity に出す。aka-radius は `@` のない ID を解析で断っていた（`EAP_IDENTITY_INVALID`）ので、フル認証の ID を求め直す流れに入らず拒否になった。PC は再起動やネットワークの設定の削除でも ID を保つので、つながれないままになる。v1.2.0 以前も同じ作りで、仮名と高速再認証を使わない環境でも起きる。
- 直し（aka-radius。設計概要 §17.1 の W1）: realm のない仮名・再認証 ID を受けて、ふつうの振り分けに流す（文脈がなければフル認証の ID を求める → 仮名か永続 ID）。永続 ID は今までどおり realm が要る。realm のない ID で始まった認証では、次の再認証 ID にも realm を付けない。
- 確かめ: 手元の検証環境のケース（`../cases/realmless_*.yaml`、`../results/realmless.txt`。直す前は拒否、直した後は通る）と、実機（場面 a）。

### エッジの切り替え（場面 h）

AP の認証の接続のあるエッジのテナントのポートを止めて、PC（Session-Timeout 120）の認証で見た。止めるのは届く向きだけ（エッジからの返事は AP に届く）。

| 止め方 | AP から見た形 | 切り替わるまで | その認証 |
|---|---|---|---|
| 黙って落とす。止めて 38 秒後に端末を手でつなぎ直す | 生きて見える接続に要求を送り、返事がない。そこへエッジの切断が届く | 約 1.5 秒 | もう一方のエッジ経由で高速再認証 成功。次の認証し直し（止めたまま）も成功 |
| 断る（TCP のリセットを返す）。約 100 秒後の認証し直し | 接続はすぐ切れる。次の要求で張り直しが断られる | 約 2 秒 | 高速再認証 成功 |
| 黙って落とす。約 110 秒後の認証し直し | 接続は約 40 秒でエッジの側から切れる。張り直しに返事がない | 認証 139 秒、Accounting 273 秒 | AP が張り直しの時間切れ（約 130 秒）まで待ってから切り替える。PC は自分で戻り、溜まっていた要求 2 つが同時に届いて、フル認証で通った |

- 文脈はエッジに依らないので、切り替わった先でそのまま高速再認証が通る（スマートフォンも、切り替わった後の 1 時間ごとの認証し直しが 6 回続けて通った）。
- 3 つ目の形（AP が切断を知っていて、張り直しに返事がない）では、切り替えが AP の接続の時間切れを待つ。その間に端末があきらめると、つながらないままになる（12-07 の 1 回目は、スマートフォンが再試行をやめ、止めた規則が自動で戻るまで約 15 分つながらなかった）。この時間は AP の側のもので、エッジと aka-radius の側では縮められない。届く向きだけを止める試験の形で起きやすく、エッジのホストごと止まったとき（切断が AP に届かない）は 1 つ目の形になる見込み（確かめていない）。
- 切り替わった後、AP は元のエッジに自分では戻らない。認証と Accounting のサーバーは別々に選ばれるので、片方だけ別のエッジに寄ったままになることがある（動きに差し支えはない）。
- 3 つ目の形で切り替わったとき、溜まっていた Accounting が順不同で届き、acct に `ACCT_SEQUENCE_ERR`（WARN）が 1 件出た。

### 見つけたこと（直していない）

- **AP・グループの「接続」の表示**: 1 つの登録から複数の接続が張られるとき（この AP は認証と Accounting の 2 本。グループは複数の機器）、1 本が切れると、残りがつながっていても画面の接続の状態が「未接続」になる（エッジが、登録ごとに接続の有無を 1 つだけ持つため）。認証には影響しない。次の版で直す（概要 §19）。
- **Session-Timeout で切られた後、端末が戻らないことがある**: PC は、約 70 回の認証し直しのうち 2 回（何も止めていないとき）、切られた後に認証を始めず、「つながっているが通信できない」表示のまま止まった（手でつなぎ直すと通る）。その間、AP から要求は来ていない。受入試験の予行で記録した無線の側のつながらない時間（`docs/acceptance-test.md` 11.1）と同じ形で、原因は分かっていない。Session-Timeout 120 秒は確かめのための値で、ふだんの値（1 時間など）では起きる回数も少ない。

### 片付け

確かめ用の SIM・グループ・配置・テナントを消した（エッジからテナントのコンテナが消え、ポートが空いた）。AP と端末の設定は持ち主が戻した。発行の設定（`both`）と鍵のファイルは残してある。

### 確かめていないこと

- iPhone、EAP-AKA'（PC の設定に選択肢がない。スマートフォンは EAP-AKA で取った）。
- 鍵のファイルを失う場面と、永続 ID を返さない設定の端末（手元の検証環境と、別の EAP サーバーを相手にした基準取りで確かめた）。
- エッジのホストごと止めたときの切り替え、ほかの AP の製品。
- 前の版へ戻す流れ（戻す基準に当たらなかった）。

## Chargeable-User-Identity を実機の AP で確かめる（2026-12-30〜2027-01-01）

aka-radius の Chargeable-User-Identity（CUI。RFC 4372。aka-radius の設計概要 §8.7、運用ガイド 14 章）を、CUI を求める設定のできる実機の AP で確かめた。手元の検証環境の通し（[../README.md](../README.md) の「Chargeable-User-Identity」。29 項目）で確かめられなかった、実機の AP の動き・本物のエッジ（RadSec）を通すこと・期間の区切りをまたぐ場面が対象。

- 版: aka-radius `ab4e3f2`、aka-provisioner `3979689`（CUI から加入者を引く口の中継）。aka-ossbss の画面はまだないので、加入者ごとの設定と逆引きは、管理面から aka-provisioner を通して管理API を直接呼んだ。
- 経路: 端末 → AP（平文の RADIUS）→ 拠点の RadSec のプロキシ（OpenWrt の radsecproxy 1.11.2。[Box の手順書](../../../docs/box-guide.md) の形）→ エッジ 2 台 → aka-radius。テナントと SIM は、前から置いてある確かめ用のもの。
- AP: hostapd を使う 1 台（OpenWrt 21.02 がもとのファームウェア。hostapd 2.10 の開発版で、WPA-Enterprise と Accounting の入った full 版の `wpad`。小さい版の `wpad` には RADIUS が入っていない）。端末は Android のスマートフォン 1 台（EAP-AKA）。
- 機種名・SSID・IMSI・アドレス・ドメイン・CUI の実際の値は書かない。

### AP の設定

OpenWrt の無線の設定（`/etc/config/wireless` の wifi-iface）。ほかは、ふつうの WPA2-Enterprise の設定（認証と Accounting のサーバー、`nasid`、`acct_interval`）。

| 設定 | 意味 |
|---|---|
| `option request_cui '1'` | Access-Request に CUI を付けて求める（hostapd の `radius_request_cui=1`）。`0` なら付けない |
| `list radius_auth_req_attr '126:s:1example.net'` | 認証の要求に Operator-Name を付ける（先頭の `1` は名前の種類で、realm）。`operator_name` という設定はない |
| `list radius_acct_req_attr '126:s:1example.net'` | Accounting の要求に Operator-Name を付ける（認証とは別に書く） |
| `option auth_cache '1'` | PMKSA のキャッシュを使う（WPA-Enterprise の既定は使わない） |
| `option eap_reauth_period '60'` | 接続を切らずに、この秒数ごとに EAP をやり直す（場面 c の確かめに使った） |

設定を変えずに `wifi reload` しても無線は起動し直されない（端末はつなぎ直さない）。つなぎ直しを起こすときは、設定を変えるか、無線を落として上げる。

### 使い始め

| 日時 | したこと | 結果 |
|---|---|---|
| 12-30 23:58 | データ面の aka-radius を CUI の版に入れ替え（`RADIUS_CUI` は書かない＝既定の `requested`） | 作り直し 7 秒。外形監視は途切れず、警告なし |
| 続けて | CUI の鍵（印 1）を作り（運用ガイド 14.2）、写しを手元で暗号化して保管 | `cui-key check` が通る。`SIGHUP` で auth・acct・admin に `CUI_KEYS_RELOADED`。`/status` の `cuiKeyCount` 1 |
| 12-31 00:00 | 管理面の aka-provisioner を入れ替え | 作り直し 7 秒。下流 5/5。CUI から加入者を引く口が中継で応える |

```bash
# データ面で。AP の NAS-Identifier の頭で絞れる（170 秒で止まる）
sudo timeout 170 python3 -I radius-attrs.py wg-svc <NAS-Identifier の頭>
```

出力の例（値は作りもの）:

```
00:16:33 Access-Request nas=ap-1 CUI="\x00" Operator-Name=なし EAP 61 オクテット
00:16:33 Access-Accept nas=ap-1 CUI="~AbCdEfGhIjKlMnOpQrStUv" Operator-Name=なし Class あり EAP 4 オクテット
00:16:33 Accounting-Request Start nas=ap-1 CUI="~AbCdEfGhIjKlMnOpQrStUv" Operator-Name=なし Class あり
```

エッジの radsecproxy のログ（ふだんのログレベル）には Access-Accept の行が出ないので、属性が通ったことはデータ面のパケットで見た。

### 場面と結果

端末は置いたままで、認証し直しはルールの Session-Timeout（120 秒）か AP の設定で起こした。

| # | 場面 | 結果 | 分かったこと |
|---|---|---|---|
| a | CUI を求めない AP（`request_cui 0`） | 合格 | Access-Request に属性 89 がなく、Access-Accept にも Accounting にも CUI は付かない（auth のログの `cui_kind` は `none`）。Accounting の IMSI は Class で決まる |
| b | CUI を求める AP（`request_cui 1`） | 合格 | Access-Request の CUI は NUL 1 オクテット。Access-Accept に回転の値（`~` と 22 文字。管理API の加入者の `cui.current` と同じ）。AP は受け取った値を Accounting の Start・Interim・Stop に付ける |
| c | 認証し直し | 合格 | つなぎ直した後の要求の CUI は、また NUL（AP は接続ごとに覚え直す）。同じ期間のあいだは同じ値が返る。接続を切らない認証し直し（`eap_reauth_period`）では、AP は前に受け取った値を付けて求め、同じ値が返る。どちらも高速再認証で通る |
| d | PMKSA のキャッシュでのつなぎ直し（端末の Wi-Fi を入れ直す） | 合格 | EAP が起きず、Access-Request は 1 つも来ない。AP は、キャッシュに持っていた CUI と Class を、Stop と EAP なしの Start に付ける。acct は Stop で消したセッションを Start で作り直し（`ACCT_SESSION_RESUMED`）、IMSI が決まる。その接続は、つなぎ直しから数えた Session-Timeout で、切らずに EAP をやり直した（高速再認証） |
| e | 回転から固定へ、固定から回転へ（加入者の設定の変更） | 合格 | 変えた後の最初の認証（高速再認証。counter は続き、文脈は消えない）から、Access-Accept と Accounting の値が固定の値になる。回転に戻すと回転の値に戻る。逆引きは、固定の値 → 加入者、回転の値 → 加入者・期間・テナント（範囲が合う。Operator-Name なしで返した値に Operator-Name を付けて聞くと、範囲が合わないと返る）。セッションの一覧にも返した値が出る。ノードの上のコマンド `cui decode`（操作者と理由つき）も同じ結果 |
| f | Operator-Name | 合格 | 認証と Accounting の両方に付けると、回転の値は Operator-Name のないときと別の値になり（範囲が違う）、auth のログに `operator_name`、Accounting に CUI と Operator-Name が付いて届く。認証にだけ付けた場合、Accounting は CUI だけで届くが、IMSI は Class のセッションで決まり、WARN は出ない |
| g | 期間の区切り（日本時間の 0 時）をまたぐ | 合格 | 約 2 分ごとの高速再認証で、0 時より前の最後の Access-Accept までは前の日の値、0 時を過ぎた最初の Access-Accept から新しい値（Accounting の Start も）。0 時の直後に届いた、前の日に始まったセッションの Stop は前の日の値のままで、IMSI が決まり WARN は出ない。前の日の値も逆引きでき、期間は前の日と返る。加入者の `cui.current` と `currentUntil` も変わる |
| h | RadSec のプロキシと本物のエッジ | 合格 | 属性 89・126 は、要求も応答も、どちらもそのまま通る（エッジが手を入れるのは、NAS-Identifier、テナントの刻印、ないときに足す User-Name だけ） |
| i | `RADIUS_CUI=always` | 合格 | 求めない AP に、`requested` では返さず（a と同じ）、`always` に変えると返す。AP は、求めていなくても受け取った CUI を覚えて Accounting に付ける。設定の変更は auth だけの作り直し（7 秒。高速再認証の文脈は残る）。確かめの後、既定に戻した |

通して、認証（フル認証と高速再認証）はすべて成功、auth・acct の WARN・ERROR は 0、外形監視は途切れず、警告なし。確かめの後も、1 時間ごとの高速再認証が CUI つきで続いた。

### 分かったこと

- **hostapd は、CUI を接続ごとに覚え直す**。つなぎ直すたびに NUL で求め、Access-Accept の値を覚えて、その接続の Accounting に付ける。PMKSA のキャッシュにも持つので、EAP を経ないつなぎ直しでも Accounting に付く。求める設定にしていなくても、Access-Accept に付いていれば覚えて Accounting に付ける。
- **期間の途中で始まったセッションの Accounting は、始まったときの値のまま届く**（AP が覚えた値）。aka-radius は前の期間の値も鍵で戻せるので、IMSI は決まる（ふだんは、その前に Class のセッションで決まる）。
- **Operator-Name は、認証と Accounting で別々に付ける設定**なので、片方だけになりうる。その場合も、Accounting の IMSI は Class のセッションで決まる。
- 接続を切らない認証し直し（`eap_reauth_period`）は Accounting の Start を伴わないので、aka-radius のセッションが認証のたびに 1 件増える（Stop が来ない分は 24 時間で消える。CUI より前からの作り）。AP の電源を落としたときも Stop は届かず、同じ扱いになる。
- AP の側から端末を切る形では、端末がすぐにはつなぎ直さず、PMKSA の場面にならなかった（場面 d は、端末の Wi-Fi の入れ直しで取った）。

### 片付けと、確かめていないこと

- 加入者の設定は回転に、ルールの Session-Timeout は元の値に、`RADIUS_CUI` は既定に戻した。CUI の鍵は残してある。AP の確かめ用の設定は、aka-ossbss の画面ができた後の確かめのために残してある（電源は落としてある）。
- 確かめていないこと: aka-ossbss の画面からの設定と逆引き（まだない）、hostapd のほかの AP の製品、通信モデムつきの PC と iPhone、EAP-AKA'、`RADIUS_CUI=off` と 24 時間以外の期間（手元の検証環境と単体の試験で確かめた）、Operator-Name を Accounting にだけ付ける形、同じ固定の値を複数の SIM に付けた加入者。
