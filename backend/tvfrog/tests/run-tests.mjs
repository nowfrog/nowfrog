// Runs the TVfrog bridge tests on PHP 8.3 compiled to WebAssembly (no PHP install needed).
//   cd backend/tvfrog/tests && npm install && node run-tests.mjs
import { loadNodeRuntime } from '@php-wasm/node';
import { PHP } from '@php-wasm/universal';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');
const php = new PHP(await loadNodeRuntime('8.3', { emscriptenOptions: { processId: 1 } }));

const API = '/srv/tvfrog/admin/api';
const DATA = '/srv/tvfrog/data';
php.mkdir(API);
php.mkdir(DATA);
php.mkdir('/srv/tvfrog/tests');
for (const f of ['_tvfrog_common.php', 'ops.php', 'data_handler.php', 'auth.php']) {
  php.writeFile(`${API}/${f}`, readFileSync(join(root, 'admin/api', f)));
}
php.writeFile(`${API}/strip_fake_watch_dates.php`, readFileSync(join(root, 'migrations/strip_fake_watch_dates.php')));
php.writeFile('/srv/tvfrog/tests/unit_test.php', readFileSync(join(here, 'unit_test.php')));

let failures = 0;
const check = (cond, what) => { console.log(`${cond ? 'ok  ' : 'FAIL'} ${what}`); if (!cond) failures++; };

// 1. Unit tests
const unit = await php.run({ scriptPath: '/srv/tvfrog/tests/unit_test.php' });
process.stdout.write(unit.text);
if (!unit.text.includes('ALL PASSED')) failures++;

// 2. Endpoints, as the web app and nowfrog call them
const TOKEN = 'test-token-for-the-wasm-run'; // secrets-ok (fake)
php.writeFile(`${API}/.auth_tokens`, JSON.stringify([{ token: createHash('sha256').update(TOKEN).digest('hex'), created: 1 }]));
const sample = JSON.stringify({
  userLists: { Watchlist: [64501], Seen: [4, 169, 'al-1111'] }, followedShows: [64501],
  watchedEpisodes: { '4': { '1-1': '2017-07-30', '1-2': true } },
  showData: Object.fromEntries(Array.from({ length: 12 }, (_, i) => [String(i + 1), { id: i + 1, name: `Show ${i + 1}` }])),
});
php.writeFile(`${DATA}/app_data.json`, sample);

async function call(script, { method = 'GET', body, headers = {} } = {}) {
  const server = { REQUEST_METHOD: method, HTTP_X_AUTH_TOKEN: headers['X-Auth-Token'] ?? TOKEN };
  for (const [k, v] of Object.entries(headers)) server['HTTP_' + k.toUpperCase().replace(/-/g, '_')] = v;
  const r = await php.run({ scriptPath: `${API}/${script}`, method, body: body === undefined ? undefined : new TextEncoder().encode(body), headers, $_SERVER: server });
  let json = null;
  try { json = JSON.parse(r.text); } catch {}
  return { status: r.httpStatusCode, text: r.text, json, headers: r.headers };
}
const fileNow = () => php.readFileAsText(`${DATA}/app_data.json`);

let r = await call('data_handler.php', { headers: { 'X-Auth-Token': 'wrong' } });
check(r.status === 401, 'GET without a valid token is 401');
r = await call('data_handler.php');
check(r.status === 200 && r.text === sample, 'GET returns the file byte for byte');
const etag = (r.headers.etag || r.headers.ETag || [])[0];
check(typeof etag === 'string' && etag.startsWith('"'), 'GET sends an ETag');
r = await call('data_handler.php', { headers: { 'If-None-Match': etag } });
check(r.status === 304, 'GET with the same ETag is 304');

r = await call('data_handler.php', { method: 'POST', body: 'null' });
check(r.status === 400, 'POST null is refused (was stored before)');
r = await call('data_handler.php', { method: 'POST', body: JSON.stringify({ userLists: {}, followedShows: [], watchedEpisodes: {}, showData: {} }) });
check(r.status === 409 && fileNow() === sample, 'POST of an empty document over real data is refused (data-loss bug)');
r = await call('data_handler.php', { method: 'POST', body: sample.replace('"Seen"', '"Seen2"'), headers: { 'If-Match': '"stale"' } });
check(r.status === 412 && fileNow() === sample, 'POST with a stale If-Match is 412');
const edited = sample.replace('"followedShows":[64501]', '"followedShows":[64501,4]');
r = await call('data_handler.php', { method: 'POST', body: edited, headers: { 'If-Match': etag } });
check(r.status === 200 && r.json?.success === true && fileNow() === edited, 'POST with the right If-Match writes');
r = await call('data_handler.php', { method: 'POST', body: sample });
check(r.status === 200 && fileNow() === sample, 'POST without If-Match still works (old web app)');
check(php.fileExists(`${DATA}/backups/app_data-prev.json`), 'a backup is kept before writing');
r = await call('data_handler.php', { method: 'DELETE' });
check(r.status === 405, 'other methods are 405');

const batch = { opId: '00000000-0000-4000-8000-000000000001', ops: [
  { type: 'watch', showId: 4, episodes: ['1-3'], at: '2026-12-01T08:00:00Z' },
  { type: 'listAdd', list: 'Favourites', showId: 'al-1111' }] };
r = await call('data_handler.php');
const before = (r.headers.etag || [])[0];
r = await call('ops.php', { method: 'POST', body: JSON.stringify(batch) });
check(r.status === 200 && r.json?.success && r.json.applied === 2 && r.json.before === before, 'ops.php applies a batch and reports the version before');
let doc = JSON.parse(fileNow());
check(doc.watchedEpisodes['4']['1-3'] === '2026-12-01T08:00:00Z' && doc.userLists.Favourites[0] === 'al-1111', 'ops.php wrote the changes');
check(Array.isArray(doc.userLists.Seen) && doc.userLists.Seen[0] === 4, 'ids keep their JSON type');
const after = (await call('data_handler.php')).headers.etag[0];
check(r.json.etag === after, 'ops.php reports the new ETag');
r = await call('ops.php', { method: 'POST', body: JSON.stringify(batch) });
check(r.json?.duplicate === true, 'the same opId twice is a duplicate');
check(JSON.parse(fileNow()).userLists.Favourites.length === 1, 'duplicate not applied again');
r = await call('ops.php', { method: 'POST', body: JSON.stringify({ opId: '00000000-0000-4000-8000-000000000002', ops: [{ type: 'listDelete', list: 'Seen' }] }) });
check(r.status === 400 && r.json?.message.includes('Protected'), 'ops.php refuses to delete Seen');
r = await call('ops.php', { method: 'POST', body: '{"ops":[]}' });
check(r.status === 400, 'ops.php needs an opId and ops');

// 3. Auth
php.writeFile(`${API}/.password_hash`, (await php.run({ code: '<?php echo password_hash("pw-for-tests", PASSWORD_BCRYPT, ["cost" => 4]);' })).text); // secrets-ok (fake)
r = await call('auth.php', { method: 'POST', body: JSON.stringify({ action: 'login', password: 'pw-for-tests', deviceName: 'nowfrog <iPhone>' }) }); // secrets-ok (fake)
check(r.status === 200 && /^[0-9a-f]{64}$/.test(r.json?.token ?? ''), 'login returns a token');
const newToken = r.json.token;
const tokens = JSON.parse(php.readFileAsText(`${API}/.auth_tokens`));
check(tokens.length === 2 && tokens[1].device === 'nowfrog iPhone', 'login stores the device name (cleaned)');
r = await call('data_handler.php', { headers: { 'X-Auth-Token': newToken } });
check(r.status === 200, 'the new token works on the original-style check');
r = await call('auth.php', { method: 'POST', body: JSON.stringify({ action: 'verify', token: newToken }) });
check(r.json?.valid === true, 'verify');
r = await call('auth.php', { method: 'POST', body: JSON.stringify({ action: 'logout', token: newToken }) });
check(r.json?.success === true && JSON.parse(php.readFileAsText(`${API}/.auth_tokens`)).length === 1, 'logout removes the token');
r = await call('auth.php', { method: 'POST', body: JSON.stringify({ action: 'devices' }) });
check(r.status === 200 && r.json.devices.length === 1 && !r.text.includes(tokens[0].token), 'devices lists logins without hashes');

// 4. Migration over HTTP: dry run, then apply
r = await call('strip_fake_watch_dates.php', { method: 'POST', body: '{}' });
check(r.status === 200 && r.json.applied === false && r.json.changed === 1 && JSON.parse(fileNow()).watchedEpisodes['4']['1-1'] === '2017-07-30', 'migration dry run changes nothing');
r = await call('strip_fake_watch_dates.php', { method: 'POST', body: '{"apply":true}' });
doc = JSON.parse(fileNow());
check(r.json.applied === true && doc.watchedEpisodes['4']['1-1'] === true && doc.watchedEpisodes['4']['1-3'] === '2026-12-01T08:00:00Z', 'migration strips day dates and keeps real timestamps');
check(php.fileExists(`${DATA}/${r.json.backup.replace('data/', '')}`), 'migration made its backup first');

// 3. auth.php on a real PHP: WebAssembly's flock() never blocks, so lock bugs only show on a native binary.
//    Set PHP_BIN (or have `php` on PATH); skipped with a note otherwise.
{
  const { spawnSync } = await import('node:child_process');
  const native = spawnSync(process.env.PHP_BIN || 'php', [join(here, 'native_auth_test.php')], { encoding: 'utf8', timeout: 120000 });
  if (native.error) {
    console.log('skip native auth.php test (no PHP binary: set PHP_BIN)');
  } else {
    process.stdout.write(native.stdout + native.stderr);
    if (native.status !== 0) failures++;
  }
}

console.log(failures === 0 ? '\nALL BACKEND TESTS PASSED' : `\n${failures} FAILED`);
process.exit(failures === 0 ? 0 : 1);
