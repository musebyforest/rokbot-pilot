// RokBot phone-entry driver: admin setup -> Gemini model -> pair -> create bot -> 1 smoke round.
// Usage: node entry-drive.mjs <setupKeyFile> <adminPasswordFile> <geminiKeyFile>
import { readFileSync, writeFileSync } from 'node:fs';

const BASE = 'http://127.0.0.1:18080';
const [setupKeyFile, adminPwFile, geminiKeyFile] = process.argv.slice(2);
const read = (f) => readFileSync(f, 'utf8').trim();
const log = (...a) => console.log(new Date().toISOString(), ...a);

let cookie = '';
async function req(method, path, body, { admin = false, bearer = null } = {}) {
  const headers = { 'content-type': 'application/json' };
  if (admin) { headers['x-rokbot-csrf'] = '1'; if (cookie) headers.cookie = cookie; }
  if (bearer) headers.authorization = `Bearer ${bearer}`;
  const res = await fetch(BASE + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  const setCookie = res.headers.get('set-cookie');
  if (setCookie) cookie = setCookie.split(';')[0];
  const text = await res.text();
  let json = null; try { json = JSON.parse(text); } catch {}
  return { status: res.status, json, text: text.slice(0, 2000) };
}
const rpc = (token, method, args) => req('POST', `/api/${method}`, args, { bearer: token });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function entryText(e) {
  const c = e?.message?.content ?? e?.content ?? e?.text ?? '';
  return typeof c === 'string' ? c : JSON.stringify(c);
}
async function transcript(token, agentId) {
  const r = await rpc(token, 'getAgentTranscript', { id: agentId });
  if (r.status !== 200) throw new Error(`getAgentTranscript ${r.status}: ${r.text}`);
  return Array.isArray(r.json) ? r.json : (r.json?.entries ?? r.json?.transcript ?? []);
}
async function waitReply(token, agentId, { afterCount, needle, timeoutMs = 600000 }) {
  const start = Date.now();
  let last = [];
  while (Date.now() - start < timeoutMs) {
    last = await transcript(token, agentId).catch(() => last);
    const fresh = last.slice(afterCount);
    const botTexts = fresh.filter((e) => e.kind === 'send-message').map(entryText);
    const hit = botTexts.find((t) => t.includes(needle));
    if (hit) return { entries: last, botTexts, hit };
    log(`smoke: entries=${last.length} botTexts=${botTexts.length}`);
    await sleep(8000);
  }
  return { entries: last, botTexts: [], hit: null };
}

async function main() {
  const adminPassword = read(adminPwFile);
  const session = await req('GET', '/admin/api/session');
  log('session', session.status, JSON.stringify(session.json));
  if (!session.json?.initialized) {
    const setup = await req('POST', '/admin/api/setup', { setupKey: read(setupKeyFile), password: adminPassword }, { admin: true });
    log('setup', setup.status, setup.text);
    if (setup.status !== 200) throw new Error('setup failed');
  } else {
    const login = await req('POST', '/admin/api/login', { password: adminPassword }, { admin: true });
    log('login', login.status);
    if (login.status !== 200) throw new Error('login failed');
  }

  const save = await req('PUT', '/admin/api/model', {
    apiFormat: 'openai',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    apiKey: read(geminiKeyFile),
    model: 'gemini-3.5-flash-lite'
  }, { admin: true });
  log('model save', save.status, save.text.slice(0, 300));
  if (save.status !== 200) throw new Error('model save failed');
  const test = await req('POST', '/admin/api/model/test', {}, { admin: true });
  log('model test', test.status, test.text.slice(0, 300));

  const pair = await req('POST', '/connect/pair', { password: adminPassword, deviceName: 'rokbot-entry-driver', platform: 'desktop' });
  log('pair', pair.status);
  if (pair.status !== 201) throw new Error('pair failed');
  const token = pair.json.token;

  // reuse existing bot if present (codespace restart), else create
  let agentId = null;
  const list = await rpc(token, 'listAgents', {});
  const agents = list.json?.agents ?? list.json ?? [];
  const existing = Array.isArray(agents) ? agents.find((a) => a.name === '缪斯备用') : null;
  if (existing) { agentId = existing.id; log('reuse agent', agentId); }
  else {
    // createAgent 500s during Box cold start (pilot-proven); retry until Box is warm
    for (let i = 1; i <= 16 && !agentId; i++) {
      const created = await rpc(token, 'createAgent', { name: '缪斯备用', description: 'forest 的手机备用 Agent，由 Muse 部署在自有主机上。' });
      log(`createAgent try${i}`, created.status, created.text.slice(0, 200));
      agentId = created.json?.agent?.id ?? created.json?.id;
      if (!agentId) await sleep(15000);
    }
    if (!agentId) throw new Error('no agent id after retries');
  }
  writeFileSync('entry-agent-id.txt', agentId);
  await rpc(token, 'openAgent', { id: agentId });

  const before = (await transcript(token, agentId)).length;
  const p = await rpc(token, 'sendPrompt', { agentId, prompt: '用一句话介绍你自己，并回复标记 ENTRY-READY。', clientNonce: 'entry-1' });
  log('sendPrompt', p.status, p.text.slice(0, 200));
  const r = await waitReply(token, agentId, { afterCount: before, needle: 'ENTRY-READY' });
  log('SMOKE botTexts:', JSON.stringify(r.botTexts));
  writeFileSync('entry-ready.json', JSON.stringify({ agentId, ready: !!r.hit, botTexts: r.botTexts, modelTest: test.json ?? test.text }, null, 2));
  if (!r.hit) throw new Error('smoke round did not produce ENTRY-READY');
  log('ENTRY-DRIVER DONE');
}
main().catch((e) => { console.error('ENTRY-DRIVER-ERROR', e.message); process.exit(1); });
