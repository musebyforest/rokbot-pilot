// RokBot pilot driver: admin setup -> model config -> pair -> create bot -> 2 chat rounds.
// Usage: node rokbot-drive.mjs <setupKeyFile> <adminPasswordFile> <zaiKeyFile> [mode]
// mode: full (default) | transcript <agentId>
import { readFileSync, writeFileSync } from 'node:fs';

const BASE = 'http://127.0.0.1:18080';
const [setupKeyFile, adminPwFile, zaiKeyFile, mode = 'full', argAgentId] = process.argv.slice(2);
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
  const entries = Array.isArray(r.json) ? r.json : (r.json?.entries ?? r.json?.transcript ?? []);
  return entries;
}
async function waitReply(token, agentId, { afterCount, needle, timeoutMs = 600000, label }) {
  const start = Date.now();
  let last = [];
  while (Date.now() - start < timeoutMs) {
    last = await transcript(token, agentId).catch((e) => { log('transcript err', e.message); return last; });
    const fresh = last.slice(afterCount);
    const botTexts = fresh.filter((e) => e.kind === 'send-message').map(entryText);
    const hit = botTexts.find((t) => t.includes(needle));
    if (hit) return { entries: last, botTexts, hit };
    // surface pending approval-ish entries for manual handling
    const kinds = [...new Set(fresh.map((e) => e.kind))];
    log(`${label}: entries=${last.length} freshKinds=${kinds.join(',')} botTexts=${botTexts.length}`);
    await sleep(8000);
  }
  return { entries: last, botTexts: last.slice(afterCount).filter((e) => e.kind === 'send-message').map(entryText), hit: null };
}

async function main() {
  const adminPassword = read(adminPwFile);
  if (mode === 'transcript') {
    const pair = await req('POST', '/connect/pair', { password: adminPassword, deviceName: 'rokbot-pilot-driver', platform: 'desktop' });
    if (pair.status !== 201) throw new Error(`pair ${pair.status}: ${pair.text}`);
    const entries = await transcript(pair.json.token, argAgentId);
    writeFileSync('transcript-dump.json', JSON.stringify(entries, null, 2));
    for (const e of entries) log('ENTRY', e.kind, entryText(e).slice(0, 300));
    return;
  }

  const session = await req('GET', '/admin/api/session');
  log('session', session.status, JSON.stringify(session.json));
  if (!session.json?.initialized) {
    const setupKey = read(setupKeyFile);
    const setup = await req('POST', '/admin/api/setup', { setupKey, password: adminPassword }, { admin: true });
    log('setup', setup.status, setup.text);
    if (setup.status !== 200) throw new Error('setup failed');
  } else {
    const login = await req('POST', '/admin/api/login', { password: adminPassword }, { admin: true });
    log('login', login.status, login.text);
    if (login.status !== 200) throw new Error('login failed');
  }
  const status = await req('GET', '/admin/api/status', undefined, { admin: true });
  log('status', status.status, status.text.slice(0, 600));

  const zaiKey = read(zaiKeyFile);
  const save = await req('PUT', '/admin/api/model', { apiFormat: 'openai', baseUrl: 'https://api.z.ai/api/paas/v4', apiKey: zaiKey, model: 'glm-4.5-flash' }, { admin: true });
  log('model save', save.status, save.text.slice(0, 400));
  if (save.status !== 200) throw new Error('model save failed');
  const test = await req('POST', '/admin/api/model/test', {}, { admin: true });
  log('model test', test.status, test.text.slice(0, 400));

  const pair = await req('POST', '/connect/pair', { password: adminPassword, deviceName: 'rokbot-pilot-driver', platform: 'desktop' });
  log('pair', pair.status, pair.json ? `deviceId=${pair.json.deviceId} user=${JSON.stringify(pair.json.user)}` : pair.text);
  if (pair.status !== 201) throw new Error('pair failed');
  const token = pair.json.token;

  const created = await rpc(token, 'createAgent', { name: 'PilotBot', description: 'RokBot bounded pilot bot' });
  log('createAgent', created.status, created.text.slice(0, 400));
  const agentId = created.json?.agent?.id ?? created.json?.id;
  if (!agentId) throw new Error('no agent id');
  log('agentId', agentId);
  writeFileSync('pilot-agent-id.txt', agentId);
  const opened = await rpc(token, 'openAgent', { id: agentId });
  log('openAgent', opened.status, opened.text.slice(0, 200));

  const marker = 'PILOT-OK-20261211';
  const before1 = (await transcript(token, agentId)).length;
  const p1 = await rpc(token, 'sendPrompt', { agentId, prompt: `Reply with exactly this marker: ${marker} and then tell me what 17 + 25 equals. Keep it to two short lines.`, clientNonce: 'pilot-1' });
  log('sendPrompt1', p1.status, p1.text.slice(0, 300));
  const r1 = await waitReply(token, agentId, { afterCount: before1, needle: marker, label: 'round1' });
  log('ROUND1 botTexts:', JSON.stringify(r1.botTexts));

  const before2 = r1.entries.length;
  const p2 = await rpc(token, 'sendPrompt', { agentId, prompt: 'What marker word did you just say? Then use your terminal/shell tool to run: date -Is && echo ' + marker + ' > ~/pilot-marker.txt && cat ~/pilot-marker.txt — and report the exact output.', clientNonce: 'pilot-2' });
  log('sendPrompt2', p2.status, p2.text.slice(0, 300));
  const r2 = await waitReply(token, agentId, { afterCount: before2, needle: marker, label: 'round2', timeoutMs: 900000 });
  log('ROUND2 botTexts:', JSON.stringify(r2.botTexts));

  writeFileSync('transcript-dump.json', JSON.stringify(r2.entries, null, 2));
  writeFileSync('pilot-chat-summary.json', JSON.stringify({ agentId, marker, round1: r1.botTexts, round2: r2.botTexts, modelTest: test.json ?? test.text }, null, 2));
  log('DONE');
}
main().catch((e) => { console.error('DRIVER-ERROR', e.message); process.exit(1); });
