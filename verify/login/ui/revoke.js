// 自分の画面で「この端末以外を全部終える」を押す。__A1__ = 項目
async page => {
  /*LIB*/
  await page.goto(CUST + '/me');
  const n = await page.locator('form[action^="/me/sessions/"][action$="/revoke"]').count();
  await submit('form[action="/me/sessions/revoke-others"]');
  const t = await body();
  mark('__A1__', t.includes('ほかのセッションを全部終えました'), `自分の画面でほかの端末のセッションを全部終えられる（終える前のほかのセッション ${n}、${path()}）`);
  return done();
}
