// Access のワンタイム PIN を入れてログインする（__A1__ = PIN）。入力欄は枠（iframe）の中にあることがある
async page => {
  /*LIB*/
  let scope = page;
  if (!(await page.getByRole('textbox', { name: 'Code' }).count())) scope = page.frameLocator('iframe').first();
  await scope.getByRole('textbox', { name: 'Code' }).fill('__A1__');
  await scope.getByRole('button', { name: /Verify/i }).click();
  await sleep(5000);
  mark('A1', page.url().startsWith(OPS) && (await body()).includes('システム管理者'), `運用の入口に Access でログインできる（${path()}）`);
  return done();
}
