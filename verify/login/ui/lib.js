  // ---- 共通の部品（drive.sh が各台本の /*LIB*/ に差し込む）----
  // __OPS__ は運用の入口、__CUST__ は顧客の入口の URL。結果は {rows, out} を JSON の文字列で返す。
  const OPS = '__OPS__', CUST = '__CUST__';
  const rows = [], out = {};
  const mark = (id, ok, what) => { rows.push([id, ok ? 'PASS' : 'FAIL', what]); return ok; };
  const note = (id, what) => { rows.push([id, 'INFO', what]); };
  const done = () => JSON.stringify({ rows, out });
  const sleep = ms => page.waitForTimeout(ms);
  const body = async () => page.locator('body').innerText();
  const path = () => { const u = new URL(page.url()); return u.pathname + u.search; };
  // フォームを送り、次の画面が読み込まれるまで待つ
  async function submit(sel) {
    await page.locator(sel + ' button[type="submit"]').first().click();
    await page.waitForLoadState('load');
    await sleep(300);
  }
  // 運用の入口へ画面の要求を送る（ブラウザーのクッキーを使う。フォームの POST は hx-post と同じ口に送る。Origin のない要求なので CSRF の守りを通る）
  async function ops(m, p, f) {
    const api = page.context().request;
    const r = m === 'POST' ? await api.post(OPS + p, { form: f || {}, maxRedirects: 0, timeout: 60000 })
      : await api.get(OPS + p, { maxRedirects: 0, timeout: 60000 });
    return { s: r.status(), b: await r.text(), loc: r.headers()['location'] || '' };
  }
  // 確認コード（TOTP。SHA-1・6 桁・30 秒）を、画面の中の WebCrypto で枠の番号 counter について計算する
  async function totpAt(secret, counter) {
    return page.evaluate(async ([s, c]) => {
      const A = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
      let bits = '';
      for (const ch of s.replace(/[\s=]/g, '').toUpperCase()) bits += A.indexOf(ch).toString(2).padStart(5, '0');
      const key = new Uint8Array(Math.floor(bits.length / 8));
      for (let i = 0; i < key.length; i++) key[i] = parseInt(bits.slice(i * 8, i * 8 + 8), 2);
      const msg = new Uint8Array(8);
      let n = c;
      for (let i = 7; i >= 0; i--) { msg[i] = n & 0xff; n = Math.floor(n / 256); }
      const k = await crypto.subtle.importKey('raw', key, { name: 'HMAC', hash: 'SHA-1' }, false, ['sign']);
      const h = new Uint8Array(await crypto.subtle.sign('HMAC', k, msg));
      const o = h[19] & 0x0f;
      const v = ((h[o] & 0x7f) << 24) | (h[o + 1] << 16) | (h[o + 2] << 8) | h[o + 3];
      return String(v % 1000000).padStart(6, '0');
    }, [secret, counter]);
  }
  const counterNow = () => Math.floor(Date.now() / 30000);
  // 前に使った枠（last）より後の枠になるまで待ち、その枠の符号と枠の番号を返す（同じ符号は 1 回しか使えない）
  async function nextCode(secret, last) {
    while (counterNow() <= last) await sleep(1000);
    const c = counterNow();
    return [await totpAt(secret, c), c];
  }
  // ブラウザーのクッキーの属性を短く書く（値は出さない）
  async function cookieOf(name, url) {
    const c = (await page.context().cookies(url)).find(c => c.name === name);
    return c ? { secure: c.secure, httpOnly: c.httpOnly, sameSite: c.sameSite, path: c.path, domain: c.domain, value: c.value } : null;
  }
  // パスワード＋確認コードでログインする（成功すれば true）。st = {email, password, secret, last}。st.last を進める
  async function loginPw(st) {
    await page.goto(CUST + '/login');
    await page.fill('form[action="/login"] input[name="email"]', st.email);
    await page.fill('form[action="/login"] input[name="password"]', st.password);
    await submit('form[action="/login"]');
    if (!(await page.locator('form[action="/login/totp"]').count())) return false;
    const [code, c] = await nextCode(st.secret, st.last);
    st.last = c;
    await page.fill('form[action="/login/totp"] input[name="code"]', code);
    await submit('form[action="/login/totp"]');
    return (await page.locator('form[action="/logout"]').count()) > 0;
  }
  // 仮想の認証器（パスキー）を今の画面に付ける。CDP のセッションは次の台本でも使えるよう残す
  async function authenticator(opts) {
    const c = await page.context().newCDPSession(page);
    await c.send('WebAuthn.enable');
    const r = await c.send('WebAuthn.addVirtualAuthenticator', { options: Object.assign({
      protocol: 'ctap2', ctap2Version: 'ctap2_1', transport: 'internal', hasResidentKey: true,
      hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true }, opts || {}) });
    globalThis.__lgCdp = c;
    globalThis.__lgAuth = r.authenticatorId;
    return r.authenticatorId;
  }
  async function credentials() {
    return (await globalThis.__lgCdp.send('WebAuthn.getCredentials', { authenticatorId: globalThis.__lgAuth })).credentials;
  }
  // ---- 共通の部品ここまで ----
