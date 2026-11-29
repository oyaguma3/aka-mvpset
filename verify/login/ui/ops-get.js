// 運用の入口の画面を開き、状態の番号と文を見る。__A1__ = 項目、__A2__ = 内容、__A3__ = パス、__A4__ = 期待する状態の番号、__A5__ = 本文に含む文
async page => {
  /*LIB*/
  const r = await ops('GET', '__A3__');
  const t = r.b.replace(/<[^>]+>/g, ' ').replace(/&#43;/g, '+').replace(/\s+/g, ' ');
  mark('__A1__', r.s === Number('__A4__') && t.includes('__A5__'), `__A2__（${r.s}）`);
  out.text = t.slice(0, 2000);
  return done();
}
