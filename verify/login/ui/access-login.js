// Access のログインの画面でメールアドレスを送る（__A1__ = メールアドレス）。PIN はユーザーからもらう（10 分で切れる）
async page => {
  /*LIB*/
  await page.goto(OPS + '/');
  await page.fill('input[type=email], input[name=email]', '__A1__');
  await page.getByRole('button', { name: /Send login code/i }).click();
  await sleep(3000);
  note('A0', (await body()).split('\n').filter(l => /code|expires/i.test(l)).join(' / '));
  return done();
}
