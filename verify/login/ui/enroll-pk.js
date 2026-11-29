// 招待のリンクから、パスキー（Chrome の仮想の認証器。本人確認つき）で登録し、パスキーでログインする。
// パスキーの結び付き先（RP ID）が顧客の入口のホスト名であることと、別のホスト名の画面からは使えないことも見る。
// __A1__ = 招待のリンク、__A2__ = メールアドレス
async page => {
  /*LIB*/
  const email = '__A2__';
  const host = new URL(CUST).hostname;
  await page.goto(CUST + '/login');
  await authenticator();
  await page.goto('__A1__');
  await submit('form[action="/invite"]');
  await page.fill('form[data-passkey-enroll] input[name="name"]', '通しの鍵');
  await page.locator('form[data-passkey-enroll] button[type="submit"]').click();
  await page.waitForURL(/enrolled=passkey/, { timeout: 20000 }).catch(() => {});
  const creds = await credentials();
  mark('P1', path().includes('enrolled=passkey') && (await body()).includes('「パスキーでログイン」からログインしてください') && creds.length === 1,
    `パスキーで登録できる（${path()}、認証器のパスキー ${creds.length}）`);
  mark('P2', creds.length === 1 && creds[0].rpId === host && creds[0].isResidentCredential,
    `パスキーの結び付き先は顧客の入口のホスト名（rpId=${creds[0] ? creds[0].rpId : 'なし'}、ホスト名と同じ: ${creds[0] && creds[0].rpId === host}、利用者名なしで使える形: ${creds[0] && creds[0].isResidentCredential}）`);
  await page.locator('button[data-passkey-login]').click();
  await page.waitForSelector('form[action="/logout"]', { timeout: 20000 }).catch(() => {});
  const header = await page.locator('header').innerText().catch(() => '');
  mark('P3', header.includes(email), `パスキーでログインできる（メールアドレスもパスワードも入れずに。${path()}）`);
  // 別のホスト名の画面から、顧客の入口のホスト名に結び付いたパスキーを求める
  await page.goto(OPS + '/');
  const other = new URL(page.url()).hostname;
  const r = await page.evaluate(async rp => {
    try {
      await navigator.credentials.get({ publicKey: { challenge: crypto.getRandomValues(new Uint8Array(32)), rpId: rp, userVerification: 'required', timeout: 10000 } });
      return 'got';
    } catch (e) { return e.name; }
  }, host);
  mark('P4', r === 'SecurityError', `別のホスト名（${other}）の画面からは使えない（${r}）`);
  await page.goto(CUST + '/');
  out.credentialId = creds[0] ? creds[0].credentialId : '';
  return done();
}
