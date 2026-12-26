// 運用の入口（システム管理者）で、試験の利用者を削除する（VPS を相手にした通しの片付け）。
// __A1__ = 利用者の一覧の JSON（[{key, id}]。id はアカウントの番号。DB から読んで渡す。画面の一覧のメールアドレスは、Cloudflare の
// メールアドレスの難読化（Email Address Obfuscation）が有効だと HTML の中で書き換えられていて、照らせないため）。役割とテナントは詳細から読む。
async page => {
  /*LIB*/
  const users = JSON.parse('__A1__');
  out.deleted = {};
  for (const u of users) {
    if (!u.id) { out.deleted[u.key] = 'なし'; continue; }
    let r = await ops('GET', '/accounts/' + u.id);
    if (r.s !== 200) { out.deleted[u.key] = 'なし（' + r.s + '）'; continue; }
    const role = (r.b.match(/name="from_role" value="([^"]+)"/) || [])[1];
    const tenant = (r.b.match(/name="from_tenant" value="([^"]+)"/) || [])[1];
    r = await ops('POST', `/accounts/${u.id}/delete`, { from_role: role, from_tenant: tenant });
    out.deleted[u.key] = r.s;
  }
  let left = [];
  for (const u of users) {
    if (u.id && (await ops('GET', '/accounts/' + u.id)).s === 200) left.push(u.key);
  }
  const all = Object.values(out.deleted).every(v => v === 303 || v === 200);
  mark('Z1', all && left.length === 0, `試験の利用者を削除した（${JSON.stringify(out.deleted)}。残り ${left.join('・') || 'なし'}）`);
  return done();
}
