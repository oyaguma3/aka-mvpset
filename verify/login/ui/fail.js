// 顧客の入口のログインの 1 画面目に、誤ったパスワードを決まった間隔で送る（画面の中の fetch。同じ出どころの要求）。
// __A1__ = メールアドレスの一覧の JSON、__A2__ = パスワード、__A3__ = 間隔（ミリ秒）。out.status に状態の番号の数
async page => {
  /*LIB*/
  if (!page.url().startsWith(CUST)) await page.goto(CUST + '/login');
  const emails = JSON.parse('__A1__');
  out.status = {};
  for (const e of emails) {
    const s = await page.evaluate(async ([e, p]) => {
      const r = await fetch('/login', { method: 'POST', redirect: 'manual', body: new URLSearchParams({ email: e, password: p }) });
      return String(r.status);
    }, [e, '__A2__']);
    out.status[s] = (out.status[s] || 0) + 1;
    await sleep(Number('__A3__'));
  }
  return done();
}
