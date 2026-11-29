// __A3__ の画面を開くと、ログインの画面へ送られることを確かめる。__A1__ = 項目、__A2__ = 内容
async page => {
  /*LIB*/
  await page.goto(CUST + '__A3__');
  mark('__A1__', path().startsWith('/login') && (await page.locator('form[action="/login"]').count()) > 0, `__A2__（${path()}）`);
  return done();
}
