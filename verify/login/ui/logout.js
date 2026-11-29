// 顧客の入口でログアウトする（ログインしていなければ何もしない）
async page => {
  /*LIB*/
  await page.goto(CUST + '/');
  if (await page.locator('form[action="/logout"]').count()) await submit('form[action="/logout"]');
  note('U1', `ログアウトした（${path()}）`);
  return done();
}
