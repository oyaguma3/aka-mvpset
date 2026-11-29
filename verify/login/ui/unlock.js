// 運用の入口（システム管理者）で締め出しを解除する。
// __A1__ = user（利用者。__A2__ = アカウントの番号、__A3__ = 役割、__A4__ = テナントの番号）か remote（接続元。__A2__ = 解除する接続元）
async page => {
  /*LIB*/
  if ('__A1__' === 'user') {
    let r = await ops('GET', '/accounts/__A2__');
    const shown = r.b.includes('締め出しを解除する');
    r = await ops('POST', '/accounts/__A2__/unlock', { from_role: '__A3__', from_tenant: '__A4__' });
    out.shown = shown;
    out.status = r.s;
  } else {
    let r = await ops('GET', '/accounts');
    out.subjects = [...r.b.matchAll(/name="subject" value="([^"]+)"/g)].map(m => m[1]);
    r = out.subjects.includes('__A2__') ? await ops('POST', '/accounts/locks/unlock', { subject: '__A2__' }) : { s: 0 };
    out.status = r.s;
  }
  return done();
}
