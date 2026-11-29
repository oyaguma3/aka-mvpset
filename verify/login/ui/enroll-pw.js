// 招待のリンクから、パスワード＋確認コードで登録し、改めてログインする。クッキーの属性も見る。
// __A1__ = 招待のリンク、__A2__ = メールアドレス、__A3__ = パスワード。out.st に利用者の状態（パスワード・秘密の値・最後の枠）。
async page => {
  /*LIB*/
  const st = { email: '__A2__', password: '__A3__', secret: '', last: 0 };
  const https = CUST.startsWith('https:');
  const pre = https ? '__Host-' : '';
  await page.goto('__A1__');
  mark('E1', (await body()).includes(st.email + ' さんへの招待です'), `招待の確認の画面に利用者が出る（${path().replace(/t=[^&]+/, 't=…')}）`);
  await submit('form[action="/invite"]');
  await page.fill('form[action="/enroll/password"] input[name="password"]', st.password);
  await page.fill('form[action="/enroll/password"] input[name="confirm"]', st.password);
  await submit('form[action="/enroll/password"]');
  st.secret = (await page.locator('#totp-secret').inputValue()).trim();
  const qr = await page.locator('img[alt*="QR"]').count();
  // 招待のセッションのクッキー（登録の途中）
  const enrollCookie = await cookieOf(pre + 'ossbss_session', CUST);
  const [code, c] = await nextCode(st.secret, 0);
  st.last = c;
  await page.fill('form[action="/enroll/totp"] input[name="code"]', code);
  await submit('form[action="/enroll/totp"]');
  const t = await body();
  const filled = await page.locator('form[action="/login"] input[name="email"]').inputValue().catch(() => '');
  mark('E2', qr === 1 && t.includes('登録が済みました') && filled === st.email,
    `パスワード＋確認コードで登録できる（QR ${qr}、${path()}、メールアドレスが入った状態: ${filled === st.email}）`);
  // 1 画面目の後の途中の状態のクッキー
  await page.fill('form[action="/login"] input[name="password"]', st.password);
  await submit('form[action="/login"]');
  const flow = await cookieOf(pre + 'ossbss_flow', CUST);
  // セッションは SameSite=Lax、途中の状態は SameSite=Strict（設計概要 §5.9）。__Host- なので Domain なし（ホストだけ）・Path=/・Secure
  const okAttr = (k, ss) => k && k.httpOnly && k.sameSite === ss && k.path === '/' && !k.domain.startsWith('.') && (!https || k.secure);
  mark('K2', okAttr(flow, 'Strict'), `途中の状態のクッキー ${pre}ossbss_flow（${flow ? `Secure=${flow.secure} HttpOnly=${flow.httpOnly} SameSite=${flow.sameSite} Path=${flow.path} Domain=${flow.domain}` : 'なし'}）`);
  const [code2, c2] = await nextCode(st.secret, st.last);
  st.last = c2;
  await page.fill('form[action="/login/totp"] input[name="code"]', code2);
  await submit('form[action="/login/totp"]');
  const header = await page.locator('header').innerText().catch(() => '');
  mark('E3', (await page.locator('form[action="/logout"]').count()) > 0 && header.includes(st.email),
    `改めてパスワード＋次の確認コードでログインできる（${path()}）`);
  const sess = await cookieOf(pre + 'ossbss_session', CUST);
  mark('K1', okAttr(sess, 'Lax') && (!enrollCookie || enrollCookie.value !== sess.value),
    `セッションのクッキー ${pre}ossbss_session（${sess ? `Secure=${sess.secure} HttpOnly=${sess.httpOnly} SameSite=${sess.sameSite} Path=${sess.path} Domain=${sess.domain}` : 'なし'}、招待のセッションと値が違う）`);
  const toOps = (await page.context().cookies(OPS)).filter(k => k.name.includes('ossbss'));
  mark('K3', toOps.length === 0, `顧客の入口のクッキーは運用の入口のホスト名に送られない（${toOps.map(k => k.name).join(',') || 'なし'}）`);
  out.st = st;
  out.session = sess ? sess.value : '';
  return done();
}
