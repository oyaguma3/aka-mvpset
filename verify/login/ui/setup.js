// 運用の入口（システム管理者）で、テナントと顧客の入口の利用者を作り、招待のリンクを受け取る。
// __A1__ = テナントの名前、__A2__ = 利用者の一覧の JSON（[{key, email, role}]）。既にある利用者は招待をやり直す。
async page => {
  /*LIB*/
  const tenant = '__A1__';
  const users = JSON.parse('__A2__');
  const unesc = s => s.replace(/&amp;/g, '&').replace(/&#43;/g, '+').replace(/&quot;/g, '"');
  let r = await ops('GET', '/');
  mark('H2', r.s === 200, `運用の入口はシステム管理者で開ける（${r.s}）`);
  r = await ops('GET', '/login');
  mark('H3', r.s === 404, `運用の入口にはログインの画面がない（/login は ${r.s}）`);
  r = await ops('GET', '/tenants');
  if (!r.b.includes('>' + tenant + '<')) {
    r = await ops('POST', '/tenants', { name: tenant });
    note('S0', `テナント ${tenant} を作った（${r.s}）`);
  }
  r = await ops('GET', '/accounts');
  const m = r.b.match(new RegExp('<option value="(\\d+)"[^>]*>' + tenant + '</option>'));
  if (!m) { mark('S1', false, 'テナントの番号が見つからない'); return done(); }
  out.tenantId = m[1];
  out.links = {};
  out.ids = {};
  for (const u of users) {
    const a = r.b.match(new RegExp('<a [^>]*href="/accounts/(\\d+)"[^>]*>\\s*' + u.email.replace(/[.]/g, '\\.') + '\\s*</a>'));
    let res;
    if (a) {
      res = await ops('POST', `/accounts/${a[1]}/invite`, { from_role: u.role, from_tenant: out.tenantId });
      out.ids[u.key] = a[1];
    } else {
      res = await ops('POST', '/accounts', { email: u.email, role: u.role, tenant: out.tenantId });
    }
    const l = res.b.match(/id="invite-link"[\s\S]*?value="([^"]+)"/);
    out.links[u.key] = l ? unesc(l[1]) : '';
    if (!out.links[u.key]) note('S1', `${u.key} の招待のリンクがない（${res.s}）: ${res.b.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').slice(0, 200)}`);
  }
  r = await ops('GET', '/accounts');
  for (const u of users) {
    const a = r.b.match(new RegExp('<a [^>]*href="/accounts/(\\d+)"[^>]*>\\s*' + u.email.replace(/[.]/g, '\\.') + '\\s*</a>'));
    if (a) out.ids[u.key] = a[1];
  }
  const ok = users.every(u => out.links[u.key].startsWith(CUST + '/invite?t='));
  mark('S1', ok, `招待のリンクは顧客の入口の origin で始まる（${users.map(u => u.key + '=' + (out.links[u.key] ? new URL(out.links[u.key]).origin : 'なし')).join('、')}）`);
  return done();
}
