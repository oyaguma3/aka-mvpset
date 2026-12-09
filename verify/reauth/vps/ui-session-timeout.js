// 認可ポリシーの最初のルールの Session-Timeout を書き換える（__A1__ = IMSI、__A2__ = 秒）。一晩置く確かめの前に使う
async page => {
  await page.goto('__BASE__' + '/subscribers/__A1__/policy');
  const f = page.locator('input[name=session_timeout]').first();
  const before = await f.inputValue();
  await f.fill('__A2__');
  await page.getByRole('button', { name: '保存' }).click();
  await page.waitForSelector('[role=status], [role=alert]');
  const msg = (await page.locator('[role=status], [role=alert]').first().innerText()).slice(0, 200);
  await page.goto('__BASE__' + '/subscribers/__A1__/policy');
  return before + ' → ' + (await page.locator('input[name=session_timeout]').first().inputValue()) + ' / ' + msg;
}
