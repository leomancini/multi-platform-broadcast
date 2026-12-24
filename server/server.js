#!/usr/bin/env node
// multi-platform-broadcast-remote — receives signed requests from the paired phone and sends
// photos with the `multi-platform-broadcast` script on this mac. images only: it never sends text.
//
//   node server.js serve            run the receiver (launchd does this)
//   node server.js pair             open a 10 minute pairing window, print a six digit code
//   node server.js devices          list paired devices
//   node server.js revoke <id|all>  remove a paired device
//
// security model:
//   - the phone generates a P-256 key (secure enclave) and registers the public
//     key during pairing. pairing only works while a window opened on this mac is
//     active, with the six digit code, and the window dies after 5 wrong guesses.
//   - every other request must carry an ECDSA signature from a paired key over
//     the method, path, timestamp, a one-time nonce and the body hash.
//   - recipients are limited to the names saved in ~/.config/multi-platform-broadcast/recipients.
//   - the server only listens on this mac's tailscale address, so only devices
//     on the tailnet can reach it at all (traffic is encrypted by tailscale).

const http = require('http');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFile } = require('child_process');

const PORT = Number(process.env.MPB_PORT || 8787);
const HOME = os.homedir();
const STATE = path.join(HOME, '.config', 'multi-platform-broadcast', 'remote');
const DEVICES = path.join(STATE, 'devices.json');
const PAIRING = path.join(STATE, 'pairing.json');
const RECIPIENTS = path.join(HOME, '.config', 'multi-platform-broadcast', 'recipients');
const SENDER = process.env.MPB_BIN || path.join(HOME, '.local', 'bin', 'multi-platform-broadcast');

const FRAME = process.env.MPB_FRAME || path.join(__dirname, '..', 'frame', 'travel-log');
// photos the phone has uploaded for a preview wait here, so sharing one with several
// recipients doesn't upload it again for each. anything older than an hour is cleared
const STAGED = path.join(os.tmpdir(), 'multi-platform-broadcast-staged');
const STAGED_MS = 60 * 60 * 1000;

const MAX_BODY = 80 * 1024 * 1024;       // whole request
const MAX_IMAGES = 20;
const CLOCK_SKEW_MS = 2 * 60 * 1000;
const PAIR_WINDOW_MS = 10 * 60 * 1000;
const PAIR_ATTEMPTS = 5;
const EXTENSIONS = new Set(['jpg', 'jpeg', 'png', 'heic', 'heif', 'gif', 'webp', 'tiff']);

// ---------- state ----------

function readJSON(file, fallback) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return fallback; }
}
function writeJSON(file, value) {
  fs.mkdirSync(STATE, { recursive: true, mode: 0o700 });
  const tmp = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(value, null, 2), { mode: 0o600 });
  fs.renameSync(tmp, file);
}
const loadDevices = () => readJSON(DEVICES, []);

// how the phone app lists the saved names, from an optional file beside the recipients file:
//   fcc = FCC               shown under that name instead of the short one
//   me-whatsapp = testing   listed in a "Testing" group at the bottom, and not selected to begin with
//   someone = off           listed as usual, but not selected to begin with
const APP_NAMES = path.join(HOME, '.config', 'multi-platform-broadcast', 'app-names');
const APPS = { imessage: 'iMessage', telegram: 'Telegram', wechat: 'WeChat', whatsapp: 'WhatsApp' };
function appNames() {
  let text = '';
  try { text = fs.readFileSync(APP_NAMES, 'utf8'); } catch { return {}; }
  const names = {};
  for (const line of text.split('\n')) {
    if (/^\s*(#|$)/.test(line) || !line.includes('=')) continue;
    names[line.split('=')[0].trim().toLowerCase()] = line.slice(line.indexOf('=') + 1).trim().slice(0, 60);
  }
  return names;
}

function recipients() {
  let text = '';
  try { text = fs.readFileSync(RECIPIENTS, 'utf8'); } catch { return []; }
  const list = [];
  const shown = appNames();
  for (const line of text.split('\n')) {
    if (/^\s*(#|$)/.test(line) || !line.includes('=')) continue;
    const name = line.split('=')[0].trim().toLowerCase();
    const target = line.slice(line.indexOf('=') + 1).trim();
    const kind = (/^(telegram|wechat|whatsapp):/.exec(target) || [])[1] || 'imessage';
    // the name the app lists it under, when that isn't just the short name: the one given in the
    // app-names file; for a testing target, the app it tests; a wechat chat's own name, as wechat
    // shows it; or the short name without the app's name on the end (alvin-whatsapp is Alvin)
    const testing = (shown[name] || '').toLowerCase() === 'testing';
    const off = (shown[name] || '').toLowerCase() === 'off';
    if (off) delete shown[name];   // a mark, not a name to list it under
    const plain = name.endsWith(`-${kind}`) ? name.slice(0, -kind.length - 1) : '';
    const label = testing ? APPS[kind]
      : shown[name] || (kind === 'wechat' ? target.slice('wechat:'.length).trim().slice(0, 60) : plain && plain[0].toUpperCase() + plain.slice(1));
    if (/^[a-z0-9][a-z0-9 _-]{0,40}$/.test(name)) list.push({ name, kind, label, testing, off, photoOnly: true });   // everything is images only
  }
  return list;
}
const recipientNames = () => recipients().map((r) => r.name);
const photoOnlyNames = () => recipients().filter((r) => r.photoOnly).map((r) => r.name);
// which app each name goes out over (imessage, telegram, wechat or whatsapp); the app groups its list by this
const recipientKinds = () => Object.fromEntries(recipients().map((r) => [r.name, r.kind]));
const recipientLabels = () => Object.fromEntries(recipients().filter((r) => r.label).map((r) => [r.name, r.label]));
const offNames = () => recipients().filter((r) => r.off).map((r) => r.name);
const testingNames = () => recipients().filter((r) => r.testing).map((r) => r.name);
const imessageNames = () => recipients().filter((r) => r.kind === 'imessage').map((r) => r.name);   // the app marks these

// ---------- signatures ----------

function canonical(method, urlPath, timestamp, nonce, bodyHash) {
  return ['multi-platform-broadcast-v1', method, urlPath, timestamp, nonce, bodyHash].join('\n');
}

function verifySignature(publicKeyB64, message, signatureB64) {
  try {
    const key = crypto.createPublicKey({ key: Buffer.from(publicKeyB64, 'base64'), format: 'der', type: 'spki' });
    if (key.asymmetricKeyType !== 'ec' || key.asymmetricKeyDetails.namedCurve !== 'prime256v1') return false;
    return crypto.verify('sha256', Buffer.from(message), { key, dsaEncoding: 'der' }, Buffer.from(signatureB64, 'base64'));
  } catch { return false; }
}

const seenNonces = new Map(); // nonce -> expiry
function nonceIsFresh(nonce) {
  const now = Date.now();
  for (const [n, exp] of seenNonces) if (exp < now) seenNonces.delete(n);
  if (seenNonces.has(nonce)) return false;
  seenNonces.set(nonce, now + 2 * CLOCK_SKEW_MS + 1000);
  return true;
}

// reads the signature headers and checks their shape; returns null if malformed
function signatureHeaders(req) {
  const h = req.headers;
  const out = {
    device: h['x-device'] || '',
    timestamp: h['x-timestamp'] || '',
    nonce: h['x-nonce'] || '',
    bodyHash: h['x-body-sha256'] || '',
    signature: h['x-signature'] || '',
  };
  if (!/^\d{10,16}$/.test(out.timestamp)) return null;
  if (!/^[A-Za-z0-9_-]{16,64}$/.test(out.nonce)) return null;
  if (!/^[a-f0-9]{64}$/.test(out.bodyHash)) return null;
  if (!/^[A-Za-z0-9+/=]{40,200}$/.test(out.signature)) return null;
  if (Math.abs(Date.now() - Number(out.timestamp)) > CLOCK_SKEW_MS) return null;
  return out;
}

// ---------- throttling ----------
// limits are global: only one phone is expected to talk to this

const buckets = {};
function allow(name, max, windowMs) {
  const now = Date.now();
  const b = buckets[name] || (buckets[name] = []);
  while (b.length && b[0] < now - windowMs) b.shift();
  if (b.length >= max) return false;
  b.push(now);
  return true;
}

// ---------- http helpers ----------

function reply(res, status, body) {
  const data = JSON.stringify(body);
  res.writeHead(status, { 'content-type': 'application/json', 'content-length': Buffer.byteLength(data), 'cache-control': 'no-store' });
  res.end(data);
}
const deny = (req, res) => { reply(res, 401, { error: 'unauthorized' }); req.resume(); };

function readBody(req, limit) {
  return new Promise((resolve, reject) => {
    const declared = Number(req.headers['content-length'] || 0);
    if (declared > limit) return reject(new Error('too large'));
    const chunks = []; let size = 0;
    req.on('data', (c) => {
      size += c.length;
      if (size > limit) { reject(new Error('too large')); req.destroy(); return; }
      chunks.push(c);
    });
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

function log(...args) { console.log(new Date().toISOString(), ...args); }

// ---------- handlers ----------

async function handlePair(req, res) {
  if (!allow('pair', 10, 60 * 1000)) return reply(res, 429, { error: 'slow down' });
  const sig = signatureHeaders(req);
  if (!sig) return deny(req, res);
  let body;
  try { body = await readBody(req, 4096); } catch { return reply(res, 413, { error: 'too large' }); }
  if (crypto.createHash('sha256').update(body).digest('hex') !== sig.bodyHash) return deny(req, res);

  let json;
  try { json = JSON.parse(body.toString('utf8')); } catch { return deny(req, res); }
  const code = String(json.code || '');
  const publicKey = String(json.publicKey || '');
  const name = String(json.name || 'iphone').replace(/[^\w .'’-]/g, '').slice(0, 60) || 'iphone';
  if (!/^\d{6}$/.test(code) || !/^[A-Za-z0-9+/=]{80,200}$/.test(publicKey)) return deny(req, res);

  // the request must be signed by the key being registered
  if (!verifySignature(publicKey, canonical('POST', '/pair', sig.timestamp, sig.nonce, sig.bodyHash), sig.signature)) return deny(req, res);
  if (!nonceIsFresh(sig.nonce)) return deny(req, res);

  const pairing = readJSON(PAIRING, null);
  if (!pairing || Date.now() > pairing.expires || pairing.attemptsLeft <= 0) {
    try { fs.unlinkSync(PAIRING); } catch {}
    log('pair attempt with no open pairing window');
    return reply(res, 403, { error: 'pairing is not open. run `multi-platform-broadcast-remote pair` on the mac' });
  }
  const given = crypto.createHash('sha256').update(pairing.salt + code).digest();
  const expected = Buffer.from(pairing.codeHash, 'hex');
  if (!crypto.timingSafeEqual(given, expected)) {
    pairing.attemptsLeft -= 1;
    if (pairing.attemptsLeft <= 0) { try { fs.unlinkSync(PAIRING); } catch {} }
    else writeJSON(PAIRING, pairing);
    log(`wrong pairing code, ${Math.max(pairing.attemptsLeft, 0)} attempts left`);
    return reply(res, 403, { error: pairing.attemptsLeft > 0 ? 'wrong code' : 'too many wrong codes. run `multi-platform-broadcast-remote pair` again' });
  }

  try { fs.unlinkSync(PAIRING); } catch {}          // one use only
  const devices = loadDevices().filter((d) => d.publicKey !== publicKey);
  const id = crypto.randomBytes(6).toString('hex');
  devices.push({ id, name, publicKey, paired: new Date().toISOString() });
  writeJSON(DEVICES, devices);
  log(`paired device ${id} (${name})`);
  reply(res, 200, { device: id, recipients: recipientNames(), photoOnly: photoOnlyNames(), imessage: imessageNames(), kinds: recipientKinds(), labels: recipientLabels(), testing: testingNames(), off: offNames() });
}

// verifies the signature from the headers alone, before any body is read
function authenticate(req, urlPath) {
  const sig = signatureHeaders(req);
  if (!sig || !/^[a-f0-9]{12}$/.test(sig.device)) return null;
  const device = loadDevices().find((d) => d.id === sig.device);
  if (!device) return null;
  if (!verifySignature(device.publicKey, canonical(req.method, urlPath, sig.timestamp, sig.nonce, sig.bodyHash), sig.signature)) return null;
  if (!nonceIsFresh(sig.nonce)) return null;
  return { device, sig };
}

// the frame's title, which the phone's owner can change in the app: one short line, or '' for the usual one
function frameTitle(value) {
  if (typeof value !== 'string') return '';
  return value.replace(/[\u0000-\u001f\u007f]/g, ' ').trim().slice(0, 30);
}
const withTitle = (title) => (title ? { ...process.env, TRAVEL_LOG_TITLE: title } : process.env);

// ---------- staged photos ----------

function sweepStaged() {
  let names = [];
  try { names = fs.readdirSync(STAGED); } catch { return; }
  for (const name of names) {
    const file = path.join(STAGED, name);
    try { if (Date.now() - fs.statSync(file).mtimeMs > STAGED_MS) fs.rmSync(file, { force: true }); } catch {}
  }
}
function stagedFile(id) {
  if (typeof id !== 'string' || !/^[a-f0-9]{24}$/.test(id)) return null;
  let names = [];
  try { names = fs.readdirSync(STAGED); } catch { return null; }
  const name = names.find((n) => n.startsWith(`${id}.`) && EXTENSIONS.has(n.slice(id.length + 1)));
  return name ? path.join(STAGED, name) : null;
}

// takes one photo, keeps it for the sends that follow, and answers with the travel log
// frame the photo will go out in (the standard frame; imessage and whatsapp adjust it a little)
async function handlePreview(req, res, auth) {
  let body;
  try { body = await readBody(req, MAX_BODY); } catch { return reply(res, 413, { error: 'too large' }); }
  if (crypto.createHash('sha256').update(body).digest('hex') !== auth.sig.bodyHash) return reply(res, 401, { error: 'unauthorized' });
  let json;
  try { json = JSON.parse(body.toString('utf8')); } catch { return reply(res, 400, { error: 'bad request' }); }
  const img = json.image || {};
  const ext = String(img.ext || '').toLowerCase();
  if (!EXTENSIONS.has(ext) || typeof img.data !== 'string' || !img.data) return reply(res, 400, { error: 'bad image' });

  sweepStaged();
  fs.mkdirSync(STAGED, { recursive: true, mode: 0o700 });
  const id = crypto.randomBytes(12).toString('hex');
  const file = path.join(STAGED, `${id}.${ext}`);
  const framed = path.join(STAGED, `${id}.preview`);
  fs.writeFileSync(file, Buffer.from(img.data, 'base64'), { mode: 0o600 });
  execFile(FRAME, [file, framed], { timeout: 60000, env: withTitle(frameTitle(json.title)) }, (err, stdout, stderr) => {
    if (err) {
      fs.rmSync(file, { force: true }); fs.rmSync(framed, { force: true });
      log(`preview for ${auth.device.id} failed:`, (stderr || err.message).trim().split('\n').pop());
      return reply(res, 500, { error: "couldn't frame that photo" });
    }
    // sent at full size: the phone also saves it to its photo library
    let preview;
    try { preview = fs.readFileSync(framed).toString('base64'); } catch { preview = null; }
    fs.rmSync(framed, { force: true });
    if (!preview) { fs.rmSync(file, { force: true }); return reply(res, 500, { error: "couldn't frame that photo" }); }
    log(`preview for ${auth.device.id}: staged ${id}`);
    reply(res, 200, { photo: id, preview });
  });
}

// takes one photo the phone has already framed and keeps it for the sends that follow, so
// sharing it with several recipients uploads it once
async function handleStage(req, res, auth) {
  let body;
  try { body = await readBody(req, MAX_BODY); } catch { return reply(res, 413, { error: 'too large' }); }
  if (crypto.createHash('sha256').update(body).digest('hex') !== auth.sig.bodyHash) return reply(res, 401, { error: 'unauthorized' });
  let json;
  try { json = JSON.parse(body.toString('utf8')); } catch { return reply(res, 400, { error: 'bad request' }); }
  const img = json.image || {};
  const ext = String(img.ext || '').toLowerCase();
  if (!EXTENSIONS.has(ext) || typeof img.data !== 'string' || !img.data) return reply(res, 400, { error: 'bad image' });
  sweepStaged();
  fs.mkdirSync(STAGED, { recursive: true, mode: 0o700 });
  const id = crypto.randomBytes(12).toString('hex');
  fs.writeFileSync(path.join(STAGED, `${id}.${ext}`), Buffer.from(img.data, 'base64'), { mode: 0o600 });
  log(`staged ${id} for ${auth.device.id}`);
  reply(res, 200, { photo: id });
}

let sending = Promise.resolve();   // one send at a time

async function handleSend(req, res, auth) {
  let body;
  try { body = await readBody(req, MAX_BODY); } catch { return reply(res, 413, { error: 'too large' }); }
  if (crypto.createHash('sha256').update(body).digest('hex') !== auth.sig.bodyHash) return reply(res, 401, { error: 'unauthorized' });

  let json;
  try { json = JSON.parse(body.toString('utf8')); } catch { return reply(res, 400, { error: 'bad request' }); }
  const to = String(json.to || '').toLowerCase();
  // HARD RULE: images only. a request carrying any text at all is refused whole.
  if (json.text !== undefined && json.text !== null && String(json.text) !== '') return reply(res, 400, { error: 'images only: text is never sent. nothing was sent' });
  const images = Array.isArray(json.images) ? json.images : [];
  // photos already uploaded for a preview are named by their ids instead of being sent again
  const photos = Array.isArray(json.photos) ? json.photos : [];
  if (!recipientNames().includes(to)) return reply(res, 400, { error: 'unknown recipient' });
  if (images.length + photos.length > MAX_IMAGES) return reply(res, 400, { error: 'too many images' });
  if (images.length + photos.length === 0) return reply(res, 400, { error: 'nothing to send' });
  const files = [];
  for (const id of photos) {
    const file = stagedFile(id);
    if (!file) return reply(res, 410, { error: 'photo expired' });
    files.push(file);
  }

  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'multi-platform-broadcast-'));
  try {
    images.forEach((img, i) => {
      const ext = String(img.ext || '').toLowerCase();
      if (!EXTENSIONS.has(ext) || typeof img.data !== 'string') throw new Error('bad image');
      const file = path.join(dir, `photo-${i + 1}.${ext}`);
      fs.writeFileSync(file, Buffer.from(img.data, 'base64'), { mode: 0o600 });
      files.push(file);
    });
  } catch {
    fs.rmSync(dir, { recursive: true, force: true });
    return reply(res, 400, { error: 'bad image' });
  }

  // image files only; multi-platform-broadcast checks each really is an image. the phone app
  // frames its photos itself and says so, and then they go out as they are
  const args = [...(json.framed === true ? ['--framed'] : []), to, ...files];

  const run = () => new Promise((resolve) => {
    execFile(SENDER, args, { timeout: 120000, env: withTitle(frameTitle(json.title)) }, (err, stdout, stderr) => {
      fs.rmSync(dir, { recursive: true, force: true });
      if (err) {
        log(`send to ${to} from ${auth.device.id} failed:`, (stderr || err.message).trim());
        reply(res, 500, { error: (stderr || 'send failed').trim().slice(0, 300) });
      } else {
        log(`sent to ${to} from ${auth.device.id}: ${files.length} image(s)`);
        reply(res, 200, { ok: true, to, images: files.length });
      }
      resolve();
    });
  });
  sending = sending.then(run, run);
}

function serve() {
  const server = http.createServer((req, res) => {
    const urlPath = (req.url || '').split('?')[0];
    if (!process.env.MPB_BIND && !isTailscale(req.socket.remoteAddress)) { req.destroy(); return; }
    Promise.resolve().then(() => {
      if (req.method === 'POST' && urlPath === '/pair') return handlePair(req, res);

      const known = (req.method === 'GET' && urlPath === '/recipients') || (req.method === 'POST' && (urlPath === '/send' || urlPath === '/preview' || urlPath === '/stage'));
      if (!known) { reply(res, 404, { error: 'not found' }); req.resume(); return; }
      if (!allow('requests', 120, 60 * 1000)) { reply(res, 429, { error: 'slow down' }); req.resume(); return; }

      const auth = authenticate(req, urlPath);
      if (!auth) { log(`rejected unsigned/invalid ${req.method} ${urlPath}`); return deny(req, res); }
      if (urlPath === '/recipients') { req.resume(); return reply(res, 200, { recipients: recipientNames(), photoOnly: photoOnlyNames(), imessage: imessageNames(), kinds: recipientKinds(), labels: recipientLabels(), testing: testingNames(), off: offNames() }); }
      if (urlPath === '/stage') {
        if (!allow('previews', 30, 60 * 1000)) { req.resume(); return reply(res, 429, { error: 'slow down' }); }
        return handleStage(req, res, auth);
      }
      if (urlPath === '/preview') {
        if (!allow('previews', 30, 60 * 1000)) { req.resume(); return reply(res, 429, { error: 'slow down' }); }
        return handlePreview(req, res, auth);
      }
      if (!allow('sends', 60, 60 * 1000)) { req.resume(); return reply(res, 429, { error: 'slow down' }); }
      return handleSend(req, res, auth);
    }).catch((e) => { log('error', e); try { reply(res, 500, { error: 'server error' }); } catch {} });
  });
  server.headersTimeout = 15000;
  server.requestTimeout = 5 * 60 * 1000;
  sweepStaged();
  // listen only on this mac's tailscale address, so the receiver is reachable
  // from devices on the tailnet and nowhere else (not the lan, not the internet)
  const host = process.env.MPB_BIND || tailscaleAddress();
  if (!host) { log('tailscale is not up yet, exiting so launchd retries'); process.exit(1); }
  server.on('error', (e) => { log('listen failed:', e.message); process.exit(1); });
  server.listen(PORT, host, () => log(`multi-platform-broadcast-remote listening on ${host}:${PORT}`));
}

function isTailscale(addr) {
  const m = /^(?:::ffff:)?(\d+)\.(\d+)\.\d+\.\d+$/.exec(addr || '');
  return Boolean(m) && Number(m[1]) === 100 && Number(m[2]) >= 64 && Number(m[2]) <= 127;   // 100.64.0.0/10
}
function tailscaleAddress() {
  for (const list of Object.values(os.networkInterfaces()))
    for (const a of list || []) if (a.family === 'IPv4' && isTailscale(a.address)) return a.address;
  return null;
}

// ---------- cli ----------

function pair() {
  const code = String(crypto.randomInt(0, 1000000)).padStart(6, '0');
  const salt = crypto.randomBytes(16).toString('hex');
  writeJSON(PAIRING, {
    salt,
    codeHash: crypto.createHash('sha256').update(salt + code).digest('hex'),
    expires: Date.now() + PAIR_WINDOW_MS,
    attemptsLeft: PAIR_ATTEMPTS,
  });
  console.log(`\n  pairing code:  ${code.slice(0, 3)} ${code.slice(3)}\n\n  enter it in the app within 10 minutes. it works once.\n`);
}

function devices() {
  const list = loadDevices();
  if (!list.length) return console.log('no paired devices');
  for (const d of list) console.log(`${d.id}  ${d.name}  paired ${d.paired}`);
}

function revoke(id) {
  if (!id) return console.error('usage: multi-platform-broadcast-remote revoke <id|all>');
  const list = loadDevices();
  const keep = id === 'all' ? [] : list.filter((d) => d.id !== id);
  writeJSON(DEVICES, keep);
  console.log(`removed ${list.length - keep.length} device(s)`);
}

if (require.main === module) {
  const [cmd, arg] = process.argv.slice(2);
  if (cmd === 'serve') serve();
  else if (cmd === 'pair') pair();
  else if (cmd === 'devices') devices();
  else if (cmd === 'revoke') revoke(arg);
  else { console.error('usage: multi-platform-broadcast-remote <serve|pair|devices|revoke <id|all>>'); process.exit(1); }
}

module.exports = { canonical };
