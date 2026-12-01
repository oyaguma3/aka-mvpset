// 画面の要求を 1 つ送り、状態・行き先・時間・画面の誤りの文を返す（__A1__ = {m, p, f} の JSON の base64）。
// ブラウザーの Cookie（Cloudflare Access）を使う。フォームの POST は Origin のない要求なので CSRF の守りを通る。
async page => {
  const U = '__BASE__';
  const r = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('__A1__'), c => c.charCodeAt(0))));
  const api = page.context().request, t = Date.now();
  const res = r.m === 'POST'
    ? await api.post(U + r.p, { form: r.f, maxRedirects: 5, timeout: 120000 })
    : await api.get(U + r.p, { maxRedirects: 5, timeout: 120000 });
  const ms = Date.now() - t, b = await res.text();
  const pick = re => [...b.matchAll(re)].map(m => m[1].replace(/<[^>]+>/g, '').replace(/\s+/g, ' ').trim()).filter(Boolean);
  return JSON.stringify({ s: res.status(), u: res.url().replace(U, ''), ms,
    alert: pick(/role="alert"[^>]*>([\s\S]*?)<\/div>/g).slice(0, 3),
    fieldError: pick(/class="[^"]*text-error[^"]*"[^>]*>([\s\S]*?)<\//g).slice(0, 3),
    li: pick(/<li>([\s\S]*?)<\/li>/g).filter(x => /人/.test(x)).slice(0, 4) });
}
