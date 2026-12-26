# ログインの内蔵の検証機の通し（verify/login）

aka-ossbss の顧客の入口（テナントの利用者が Cloudflare Access ではなく aka-ossbss のログインで入る入口。aka-ossbss の設計概要 §5.2〜§5.10、運用ガイド 15 章）を、検証機の compose（aka-ossbss・PostgreSQL・cloudflared の本番の形）と Cloudflare 越しの https のホスト名で確かめる。手元と CI のブラウザーの通し（aka-ossbss の `e2e/`）で済んでいる流れはやり直さず、手元と Cloudflare 越しで違うところに絞る（確認事項 V1）。

- 相手: aka-ossbss（`refs.env` の `OSSBSS_REF`）。aka-provisioner と下流は置かない（ダッシュボードは「届かない」のまま）。
- 入口: 運用の入口は検証用の Tunnel の運用用のホスト名（Access のアプリつき）→ `aka-ossbss:8446`。顧客の入口は同じ Tunnel の顧客用のホスト名（Access なし。Cloudflare のレート制限のルール 1 つ）→ `aka-ossbss:8447`。VPS の管理面の Tunnel とは分ける（同じ Tunnel にコネクターが 2 か所あると、要求が両方に振り分けられる）。
- 利用者: A（テナントユーザー。パスワード＋確認コード）、B（テナント管理者。パスキー。Chrome の仮想の認証器）、R（実物の端末で試す人。任意。V6）。
- 画面は playwright-cli（利用者ごとに別のセッション `lg-ops`・`lg-a`・`lg-a2`・`lg-b`。クッキーを分ける）。仮想の認証器は CDP の `WebAuthn.addVirtualAuthenticator`。確認コード（TOTP）は画面の中の WebCrypto で計算する。

## ファイル

| ファイル | 内容 |
|---|---|
| `drive.sh` | 手元で動かす台本（段は下の表） |
| `login.sh` | 検証機の側の補助（compose の用意、起動、SQL、ログ、compose のネットワークの中からの curl、片付け） |
| `login-vps.sh` | 検証環境の VPS の管理面の側の補助（`VPS=1`。読むだけ。下の「検証環境の VPS を相手にした通し」） |
| `ui/lib.js` | 画面の台本の共通の部品（`/*LIB*/` に差し込む） |
| `ui/*.js` | 画面の台本（運用の入口の操作、登録、ログイン、締め出し、自分の画面） |
| `pw-config.json` | playwright-cli の設定（手元の Chrome を使う） |
| `refs.env` | 相手の aka-ossbss のコミット |
| `results/` | 結果（ホスト名・アドレス・メールを伏せたもの）。`results.tsv` は検証機（2026-11-29）、`results-vps.tsv` は検証環境の VPS（2026-12-26） |

手元の作業場所 `$WORK`（公開しない）に `site.env` を置く: `OPS`・`CUST`（2 つの入口の URL）、`ADMIN_EMAIL`（Access でログインするシステム管理者）、`OSSBSS_ACCESS_TEAM_DOMAIN`・`OSSBSS_ACCESS_AUD`、`HOME_IP`（手元の回線の公開のアドレス）。検証機の Tunnel のトークンは、利用者が端末で `~/aka-work/login-lab/tunnel-token` に置く。

## 段

```bash
WORK=<作業場所> verify/login/drive.sh <段>
```

| 段 | 内容 | 項目 |
|---|---|---|
| `prepare` | 検証機に compose・補助・値・KEK・証明書（形だけ）・トークンを置く（aka-ossbss のイメージ `lgossbss-aka-ossbss:latest` は先に手元で作って送る） | — |
| `up` | 起動して、起動のログ（運用ガイド 2.3・15.1 の 4）と cloudflared の接続を見る | O1〜O3 |
| `login-start`・`login-pin <PIN>` | 運用の入口に Access のワンタイム PIN でログインする（PIN は利用者から） | A1 |
| `entrance` | ログインしていない要求の行き先、421、Access の JWT のない運用の口 | H1・H6〜H9 |
| `setup` | 運用の入口でテナントと A・B・R を作り、招待のリンクを受け取る | H2・H3・S1 |
| `enroll-a` | A の登録（パスワード＋確認コード）とログイン、クッキーの属性 | E1〜E3・K1〜K3 |
| `enroll-b` | B の登録（パスキー）とログイン、結び付き先、別のホスト名では使えない | P1〜P4 |
| `lock-user` | 利用者の締め出しとシステム管理者の解除 | L1〜L4 |
| `lock-remote` | 接続元の締め出し、その間もパスキーで入れる、解除 | L5〜L9・R2 |
| `role` | 役割を SQL で付け替えて、入口と役割の組を確かめる（終わったら戻す） | E4・E5・H4・H5 |
| `me` | 自分の画面、再確認とトークンの入れ替え、前のトークン、ほかの端末の打ち切り | M0〜M7 |
| `guard` | 別の出どころの POST、守りのヘッダー、使えない招待、接続元を偽れない | G1〜G4 |
| `ratelimit` | Cloudflare のレート制限のルール | C1〜C3 |
| `remote` | 試行の表・監査ログ・セッション・アクセスログの接続元 | R1 |
| `logs` | 監査ログの種類、記録に秘密の値が出ない | O4・O5 |
| `real`・`real-check` | 実物の端末の試し（V6）の招待のリンクと、その後のパスキーの記録 | — |
| `anon` | `results.tsv` を伏せて `results/` に写す | — |
| `clean` | 検証機の compose と作業場所、イメージ、playwright-cli のセッションを片付ける（Tunnel のトークンは残す） | — |

`LOCAL=1 LOCAL_LOG=<ログ>` を付けると、手元で動かした aka-ossbss（運用の入口は開発用の設定、顧客の入口は `http://localhost:18447`。DB は手元の `ossbss-test-pg` の `LOCAL_DB`）を相手に台本だけを試せる（`entrance`・`ratelimit` は Cloudflare が要るので試せない）。

## 結果（2026-11-29）

検証機 simwifi（N100）、aka-ossbss `09c91c6`、cloudflared 2026.10.3、PostgreSQL 18.6。**54 項目すべて PASS**（項目ごとの最後の結果。記録は `results/results.tsv`。ホスト名・アドレス・メールは伏せた）。

| 分野 | 項目 | 確かめたこと |
|---|---|---|
| 起動 | O1〜O3 | 起動のログの `customer entrance`（origin が顧客のホスト名、8446 と 8447 で待ち受け）、`password hash`（`m=65536,t=3,p=4` で 113 ms。N100 では運用ガイド 2.3 の 300〜500 ms より速いので、VPS で合わせる）、Tunnel の接続 4 本 |
| 入口とホスト名 | H1〜H9 | ログインしていない運用の入口は Access のログインへ、顧客の入口は Access なしで aka-ossbss のログインへ。運用の入口に `/login` はない。別のホスト名は 421。運用の口は JWT がなければ 401。テナントの利用者の役割にすると運用の入口は 403 で顧客の入口へ案内する |
| 登録とログイン | S1・E1〜E5 | 招待のリンクは顧客の入口の origin（https）。パスワード＋確認コードで登録し、次の確認コードでログイン。運用担当に変わった利用者の顧客の入口のセッションは使えず、DB からも消える |
| クッキー | K1〜K3 | `__Host-ossbss_session`（Secure・HttpOnly・SameSite=Lax・Path=/・Domain なし）、`__Host-ossbss_flow`（同じで SameSite=Strict）、運用の入口のホスト名には送られない |
| パスキー | P1〜P4 | 仮想の認証器で登録し、利用者名なしでログイン。RP ID は顧客のホスト名。別のホスト名（Access のログインの画面）からは SecurityError |
| 締め出し | L1〜L9 | 利用者は 5 回の誤りで締め出され、正しいパスワードでも入れない。システム管理者がアカウントの詳細から解除。接続元は 30 回で締め出され、その間もパスキーでは入れる。アカウントの一覧に締め出し中の接続元が出て、解除できる |
| 接続元 | R1・R2・G4・G5 | 試行の表・監査ログ・セッション・アクセスログの接続元は手元の回線の公開のアドレス（`Cf-Connecting-IP`）。手元から Cloudflare へは IPv6 でつなぐので IPv6 のアドレスで、試行と締め出しは設計どおり /64 にまとめる。利用者が `Cf-Connecting-IP` を書くと Cloudflare が error 1000 で断り、`X-Forwarded-For` などを書いても記録は変わらない |
| 自分の画面 | M0〜M7 | ヘッダーのメールアドレスから `/me`（no-store）。10 分を過ぎるとパスワードの変更の前に再確認へ送られ、済むとトークンが替わり、前のトークンは使えない。ほかの端末のセッションを全部終えられ、終えられた端末はログインの画面へ |
| 守り | G1〜G3 | 別の出どころの POST は 403。CSP（`frame-ancestors 'none'`・`form-action 'self'`）・no-store・nosniff・Referrer-Policy。使えない招待のリンクは同じ文 |
| レート制限 | C1〜C3 | ログインの口に 10 秒で 40 回送ると 25 回が Cloudflare の 429。15 秒後には開ける。ルールの外のパスは 40 回とも 200 |
| 記録 | O4・O5 | 監査ログに顧客の入口の操作（`login.success` の方式 2 つ、`login.lock`・`unlock`、`invite.*`、`credential.*`、`session.revoke`）。パスワード・確認コードの秘密の値・招待とセッションのトークンは、aka-ossbss・cloudflared・PostgreSQL のログと監査ログ（ファイルと DB）に出ない（対照の利用者のメールアドレスは出る） |

途中のこと（`results.tsv` に FAIL の行が残っている理由）:

- 初めは VPS の管理面と検証機のトークンが同じ Tunnel だったので、検証用の Tunnel を分けた。設定の途中で VPS の Tunnel のホスト名が書き換わり、VPS の外形監視が `OssbssUnreachable` を出した（直した後、監視ノードの DNS の否定の答えの TTL 1800 秒が切れて戻った）。
- Tunnel を作るときに、ダッシュボードの導入のコマンドが検証機のホストで実行され、ホストの cloudflared も同じ Tunnel のレプリカになっていた。compose の中の名前を引けないので、要求の 2〜3 割が Cloudflare の 502 になった（cloudflared の数の口 `cloudflared_tunnel_total_requests` で、502 の分が compose の cloudflared に届いていないと分かった）。ホストの cloudflared を消し、影響を受けた段（入口・守り・レート制限）を流し直した。
- 接続元の比べ方（IPv6 の /64、compose のネットワークの中から直接送った要求）を台本で直し、流し直した。

製品の不具合は見つからなかった。

### 実物の端末（V6。ユーザーが Windows の PC で）

- R の招待のリンクから、端末の中の認証器（同期しないパスキー）で登録し、パスキーでログインした。DB の記録は、種類 platform、transports `internal`、旗 5（UP・UV。BE・BS なし）、カウンター 1、複製の疑い 0。
- 自分の画面で、同期されるパスキー（パスワード マネージャーに保存。監査ログの `synced` が true）を足し、続けて削除した。削除の後、パスワード マネージャーの側に「このサイトから削除され、まもなくここでも削除される」という知らせが出た（Signal API の `signalUnknownCredential` が届いた）。
- 監査ログ: `invite.use`、`credential.passkey.add`（2 回。`synced` は false と true）、`login.success`（方式 passkey）、`credential.passkey.remove`。

## 検証環境の VPS を相手にした通し（2026-12-26。v1.5.0 の候補）

検証機の compose ではなく、配置済みの検証環境の VPS（管理面の aka-ossbss。aka-provisioner と下流がつながっている形）で顧客の入口を開き、同じ台本を流した（aka-mvpset の確認事項 V5-9・S3-4）。

```bash
WORK=<作業場所> VPS=1 TENANT='<既にあるテナントの名前>' verify/login/drive.sh <段>
```

- `VPS=1` では、管理面の補助は `login-vps.sh`（`ps`・`sql`・`logs`・`curl`・`audit` だけ）で、**compose の用意・起動・停止・片付けをしない**（`prepare` は補助を管理面の `~/aka-login` に置くだけ、`up` は今のログを見るだけ）。顧客の入口は、aka-ossbss の運用ガイド 15.1 の手順で先に開いておく。ノードへは配置の作業場所の `ssh_config`（`AKA_SSH_CONFIG`）で入る。
- 試験の利用者（A・B・R）は、`TENANT` に渡した既にあるテナントに足し、`clean` で画面から削除する（`ui/delete-users.js`。テナントを作らないので、課金の事実は増えない）。`KEEP_OPS=1` を付けると、運用の入口のセッションは開いたままにする。
- `role` の段は、運用の入口にログインしたシステム管理者の役割を SQL で数秒だけ変えて戻す。`lock-remote` は、手元の回線を顧客の入口のパスワードのログインから締め出して解除する。`ratelimit` は、手元の回線が Cloudflare に 10 秒ほどブロックされる。
- `PW_CONFIG` で playwright-cli の設定を差し替えられる。

結果: aka-ossbss `0696589`、cloudflared 2026.10.3。**54 項目すべて PASS**（項目ごとの最後の結果。記録は `results/results-vps.tsv`）。製品の不具合はなかった。

| こと | 中身 |
|---|---|
| ハッシュの値 | 管理面（4 GB の VPS）で、起動のログの `password hash` が `m=131072,t=6,p=4` で 285 ms、`t=8` で 314 ms、`t=10` で 372〜415 ms。目安（300〜500 ms）の中ほどになる `m=131072,t=10,p=4` にした |
| 画面の題 | `OSSBSS_SITE_NAME` を設定した。運用の入口と顧客の入口（ログインの画面を含む）のタブとヘッダーが題になり、フッターは `aka-ossbss <版>` のまま |
| 実物の利用者 | テナント管理者 1 人が、招待のやり直し → パスワード＋確認コード（認証アプリ）の登録 → ログイン → ダッシュボードまで通った |
| 開いた後の運用の入口 | テナントの利用者は 403 で断られ、顧客の入口へ案内される（H4）。システム管理者は今までどおり Access で入る |

通しの途中で分かったこと（製品の外。配置の手順書に書く）:

- **公開ホスト名を別の Tunnel へ付け替えると、DNS のレコードが消えることがある。** 付け替えの後、顧客のホスト名が権威サーバーで引けず、CNAME を足し直した。その前に名前を引いたリゾルバーは「名前なし」の答えを覚える（ゾーンの設定で最長 30 分）。付け替えの後は、権威サーバーで引けることを先に確かめる。待てないときは、curl の `--resolve`（`.curlrc` の `resolve`）と Chrome の `--host-resolver-rules` で接続先を教えれば、通しは進められる（接続先は IPv6 にする。IPv4 にすると、記録の接続元が手元の IPv4 になる）。
- **Cloudflare のメールアドレスの難読化（Email Address Obfuscation）が有効だと、画面の HTML の中のメールアドレスが書き換えられる**（`__cf_email__` の要素と、`/cdn-cgi/` のスクリプトの読み込みが足される。ブラウザーでは元のとおりに見える）。HTML を文字で照らす台本は、メールアドレスで行を探せない（`ui/delete-users.js` はアカウントの番号で探す）。本番のゾーンでは、2 つの入口のホスト名でこの機能を切ることを勧める（途中で HTML を書き換えさせない）。
- 接続元の記録（R1）は、1 回目は FAIL だった。DNS の切り分けのために IPv4 の接続先へ手で送った要求が、アクセスログに手元の IPv4 で残ったため（記録は正しい）。台本が、手元の回線の IPv4（`HOME_IP4`）も手元として数えるようにした。
