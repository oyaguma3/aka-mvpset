// 顧客の入口にログインできるか（パスワード＋確認コード、またはパスキー）を確かめる。
// __A1__ = 項目、__A2__ = 内容、__A3__ = ok（通ること）か fail（通らないこと）、__A4__ = pw か pk、__A5__ = 利用者の状態の JSON（pw のとき）
async page => {
  /*LIB*/
  const want = '__A3__', mode = '__A4__';
  let ok, msg;
  if (mode === 'pw') {
    const st = JSON.parse('__A5__');
    ok = await loginPw(st);
    out.st = st;
  } else {
    await page.goto(CUST + '/login');
    await page.locator('button[data-passkey-login]').click();
    await page.waitForSelector('form[action="/logout"]', { timeout: 15000 }).catch(() => {});
    ok = (await page.locator('form[action="/logout"]').count()) > 0;
  }
  msg = ok ? 'ログインできた' : ((await page.locator('[role="alert"]').allInnerTexts().catch(() => [])).join(' ') || path());
  mark('__A1__', ok === (want === 'ok'), `__A2__（${msg}）`);
  return done();
}
