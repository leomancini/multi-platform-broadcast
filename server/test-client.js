// end-to-end test of the receiver, standing in for the phone.
//   node test-client.js <base-url> pair <code>
//   node test-client.js <base-url> recipients
//   node test-client.js <base-url> send <to> [text] [image...]
//   node test-client.js <base-url> preview <image> [out.jpg]     stage a photo, save its framed preview
//   node test-client.js <base-url> send-staged <to> <photo id>...
//   node test-client.js <base-url> attacks
// keeps its key in ./test-key.json (delete it and revoke the device when done)
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { canonical } = require('./server.js');

const KEYFILE = path.join(__dirname, 'test-key.json');
const [base, cmd, ...rest] = process.argv.slice(2);

function loadKey() {
  if (fs.existsSync(KEYFILE)) return JSON.parse(fs.readFileSync(KEYFILE, 'utf8'));
  const { privateKey, publicKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const k = {
    privateKey: privateKey.export({ format: 'pem', type: 'pkcs8' }),
    publicKey: publicKey.export({ format: 'der', type: 'spki' }).toString('base64'),
  };
  fs.writeFileSync(KEYFILE, JSON.stringify(k), { mode: 0o600 });
  return k;
}

async function call(method, urlPath, body, opts = {}) {
  const key = opts.key || loadKey();
  const data = body ? Buffer.from(JSON.stringify(body)) : Buffer.alloc(0);
  const timestamp = String(opts.timestamp || Date.now());
  const nonce = opts.nonce || crypto.randomBytes(18).toString('base64url');
  const bodyHash = crypto.createHash('sha256').update(data).digest('hex');
  const signature = crypto.sign('sha256', Buffer.from(canonical(method, opts.signPath || urlPath, timestamp, nonce, bodyHash)), { key: key.privateKey, dsaEncoding: 'der' }).toString('base64');
  const headers = { 'x-device': opts.device ?? key.device ?? '', 'x-timestamp': timestamp, 'x-nonce': nonce, 'x-body-sha256': bodyHash, 'x-signature': signature, 'content-type': 'application/json' };
  if (opts.strip) for (const h of opts.strip) delete headers[h];
  const res = await fetch(base + urlPath, { method, headers, body: body ? (opts.tamper ? Buffer.from(JSON.stringify(opts.tamper)) : data) : undefined });
  return { status: res.status, body: await res.text() };
}

(async () => {
  const key = loadKey();
  if (cmd === 'pair') {
    const r = await call('POST', '/pair', { code: rest[0], publicKey: key.publicKey, name: 'test client' });
    console.log(r.status, r.body);
    if (r.status === 200) { key.device = JSON.parse(r.body).device; fs.writeFileSync(KEYFILE, JSON.stringify(key), { mode: 0o600 }); }
  } else if (cmd === 'recipients') {
    const r = await call('GET', '/recipients'); console.log(r.status, r.body);
  } else if (cmd === 'send') {
    const [to, text, ...files] = rest;
    const images = files.map((f) => ({ ext: path.extname(f).slice(1), data: fs.readFileSync(f).toString('base64') }));
    const r = await call('POST', '/send', text ? { to, text, images } : { to, images }); console.log(r.status, r.body);
  } else if (cmd === 'preview') {
    const [file, out] = rest;
    const r = await call('POST', '/preview', { image: { ext: path.extname(file).slice(1), data: fs.readFileSync(file).toString('base64') } });
    if (r.status !== 200) return console.log(r.status, r.body);
    const json = JSON.parse(r.body);
    if (out) fs.writeFileSync(out, Buffer.from(json.preview, 'base64'));
    console.log(r.status, 'photo', json.photo, 'preview', Buffer.from(json.preview, 'base64').length, 'bytes');
  } else if (cmd === 'send-staged') {
    const [to, ...photos] = rest;
    const r = await call('POST', '/send', { to, photos }); console.log(r.status, r.body);
  } else if (cmd === 'attacks') {
    const stranger = (() => { const { privateKey, publicKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' }); return { privateKey: privateKey.export({ format: 'pem', type: 'pkcs8' }), publicKey: publicKey.export({ format: 'der', type: 'spki' }).toString('base64') }; })();
    const body = { to: 'me', text: 'should never arrive' };
    const nonce = crypto.randomBytes(18).toString('base64url');
    const cases = {
      'no headers at all': () => fetch(base + '/send', { method: 'POST', body: JSON.stringify(body) }).then(async (r) => ({ status: r.status, body: await r.text() })),
      'unknown key, real device id': () => call('POST', '/send', body, { key: stranger, device: key.device }),
      'unknown key, made-up device id': () => call('POST', '/send', body, { key: stranger, device: 'aaaaaaaaaaaa' }),
      'missing signature': () => call('POST', '/send', body, { strip: ['x-signature'] }),
      'body swapped after signing': () => call('POST', '/send', body, { tamper: { to: 'alicia', text: 'tampered' } }),
      'signature for a different path': () => call('POST', '/send', body, { signPath: '/recipients' }),
      'stale timestamp (10 min old)': () => call('POST', '/send', body, { timestamp: Date.now() - 10 * 60 * 1000 }),
      'recipient not in saved list': () => call('POST', '/send', { to: '+15555550100', text: 'x' }),
      'pair with no window open': () => call('POST', '/pair', { code: '123456', publicKey: stranger.publicKey, name: 'x' }, { key: stranger }),
      'valid signed request (control, read-only)': () => call('GET', '/recipients', null, { nonce }),
      'same request replayed (same nonce)': () => call('GET', '/recipients', null, { nonce }),
    };
    for (const [name, fn] of Object.entries(cases)) { const r = await fn(); console.log(String(r.status).padEnd(4), name.padEnd(44), r.body.slice(0, 70)); }
  } else console.error('usage: see top of file');
})();
