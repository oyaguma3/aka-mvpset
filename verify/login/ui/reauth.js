// A: 自分の画面を開き、直近の本人確認から 10 分を過ぎた状態（drive.sh が DB で戻す）でパスワードを変える。
// 再確認に送られ、済むとセッションのトークンが替わること、変更の文を見る。__A1__ = 利用者の状態の JSON、__A2__ = 新しいパスワード
async page => {
  /*LIB*/
  const st = JSON.parse('__A1__');
  const pre = CUST.startsWith('https:') ? '__Host-' : '';
  const resp = await page.goto(CUST + '/');
  await page.locator('header a[href="/me"]').click();
  await page.waitForLoadState('load');
  const me = await page.goto(CUST + '/me');
  const cc = me ? (me.headers()['cache-control'] || '') : '';
  mark('M1', path() === '/me' && /no-store/.test(cc),
    `ヘッダーのメールアドレスから自分の画面を開ける（${path()}、Cache-Control: ${cc}）`);
  const before = await cookieOf(pre + 'ossbss_session', CUST);
  await page.goto(CUST + '/me/password');
  const atReauth = path();
  await page.fill('form[action="/me/reauth"] input[name="password"]', st.password);
  const [code, c] = await nextCode(st.secret, st.last);
  st.last = c;
  await page.fill('form[action="/me/reauth"] input[name="code"]', code);
  await submit('form[action="/me/reauth"]');
  const after = await cookieOf(pre + 'ossbss_session', CUST);
  mark('M2', atReauth.startsWith('/me/reauth?next=') && path() === '/me/password' && before && after && before.value !== after.value,
    `10 分を過ぎるとパスワードの変更の前に再確認へ送られ（${atReauth}）、済むと元の画面へ戻り（${path()}）、トークンが替わる（${before && after && before.value !== after.value}）`);
  await page.fill('form[action="/me/password"] input[name="current"]', st.password);
  await page.fill('form[action="/me/password"] input[name="password"]', '__A2__');
  await page.fill('form[action="/me/password"] input[name="confirm"]', '__A2__');
  await submit('form[action="/me/password"]');
  const t = await body();
  mark('M3', t.includes('パスワードを変えました'), `パスワードを変えられる（${path()}）`);
  if (t.includes('パスワードを変えました')) st.password = '__A2__';
  out.st = st;
  out.old = before ? before.value : '';
  return done();
}
