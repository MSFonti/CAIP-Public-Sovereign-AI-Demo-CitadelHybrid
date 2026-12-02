// Hybrid AI Citadel – demo frontend (no npm dependencies, Node 20+).
// Browser -> this server -> self-hosted gateway (local) or managed gateway (cloud).
// Subscription keys stay on the server. Telemetry is read from Log Analytics (optional).
import http from 'node:http';
import { createHash, timingSafeEqual } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const env = (k, d = '') => (process.env[k] ?? d).trim();
const PORT = Number(env('PORT', '8088'));
const LOCAL_URL = env('LOCAL_GATEWAY_URL', 'http://apim-gateway:8080').replace(/\/$/, '');
const CLOUD_URL = env('CLOUD_GATEWAY_URL').replace(/\/$/, '');
const API_KEY = env('KEY_KLINIK');
const LAW_ID = env('LAW_CUSTOMER_ID');
const TOKEN_FILE = env('LA_TOKEN_FILE', '/run/secrets/la-token');
// Optional: token of the VM managed identity via the imds-proxy container (needs "Log Analytics Reader").
const LA_IMDS_URL = env('LA_TOKEN_IMDS_URL');
// Azure Container Apps injects these when a managed identity is enabled.
const ACA_IDENTITY = { endpoint: env('IDENTITY_ENDPOINT'), header: env('IDENTITY_HEADER') };
// Optional shared password (HTTP Basic) for a publicly reachable deployment. Unset = no protection (localhost/VM tunnel).
const AUTH = { user: env('BASIC_AUTH_USER', 'demo'), pass: env('BASIC_AUTH_PASSWORD') };
// First node of the path shown in the UI.
const CLIENT_LABEL = env('CLIENT_LABEL', 'Clinic app (hospital LAN)');
// Where each class is processed, as deployed (written by scripts/add-frontend.ps1 from .citadel.env).
const ZONE = {
  controlPlane: env('ZONE_CONTROL_PLANE', 'Azure'),
  C2: env('ZONE_C2', 'Azure'),
  C0: env('ZONE_C0', 'EU data zone'),
};
const SP = { tenant: env('AZURE_TENANT_ID'), id: env('AZURE_CLIENT_ID'), secret: env('AZURE_CLIENT_SECRET') };
const API_PATH = '/ai/chat/completions';
const PUBLIC_DIR = path.join(path.dirname(fileURLToPath(import.meta.url)), 'public');

const GUID = /^[0-9a-fA-F-]{8,64}$/;

// ---------- automatic classification (stand-in for Purview / content labelling) ----------
// Rule-based and explainable: the highest class with a matching indicator wins. Nothing matched -> no label is
// sent and the gateway treats the request as C3 (fail-safe). The gateway independently checks for PII
// (AHV number, IBAN) and escalates to C3, so this classifier does not look for PII.
const W = (alt) => new RegExp(`(?<![\\p{L}\\d])(?:${alt})(?![\\p{L}\\d])`, 'giu');
const RULES = [
  { cls: 'C3', re: W('patient\\p{L}*|austrittsbericht|entlassbericht|arztbericht|krankengeschichte|krankenakte|anamnese|diagnos\\p{L}*|befund\\p{L}*|medikation|therapie\\p{L}*|laborwert\\p{L}*|geburtsdatum|geb\\.|pneumonie|operationsbericht') },
  { cls: 'C2', re: W('kostengutsprache|krankenversicherung|krankenkasse|versicherung\\p{L}*|vertrag|vertr(?:ä|ae)ge|offerte|rechnung\\p{L}*|fallnummer|personalakte|lohn|gehalt|vertraulich\\p{L}*|konfidentiell\\p{L}*|kg-\\d{4}-\\d+') },
  { cls: 'C1', re: W('intern(?:e|er|es|en)?|mitarbeitende[nr]?|dienstplan|sitzungsprotokoll|protokoll|projektplan|intranet|teamsitzung') },
  { cls: 'C0', re: W('\\p{L}*broschüre|\\p{L}*broschuere|prävention\\p{L}*|praevention\\p{L}*|öffentlich(?:e|er|es|en)?|medienmitteilung|pressemitteilung|website|webseite|flyer|öffnungszeiten|besuchszeiten|händewaschen|haendewaschen') },
];
const CLASS_TITLES = { C3: 'geheim / Patientendaten', C2: 'vertraulich', C1: 'intern', C0: 'öffentlich' };

function classify(text) {
  const s = String(text ?? '');
  for (const { cls, re } of RULES) {
    const hits = [...new Set([...s.matchAll(re)].map((m) => m[0].toLowerCase()))];
    if (hits.length) return { class: cls, title: CLASS_TITLES[cls], matches: hits.slice(0, 6), reason: 'content' };
  }
  return { class: '', title: 'nicht eindeutig', matches: [], reason: 'no-indicator' };
}

const json = (res, code, obj) => {
  res.writeHead(code, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
  res.end(JSON.stringify(obj));
};

const readBody = (req) => new Promise((resolve, reject) => {
  let data = '';
  req.on('data', (c) => { data += c; if (data.length > 200_000) { reject(new Error('body too large')); req.destroy(); } });
  req.on('end', () => resolve(data));
  req.on('error', reject);
});

// ---------- chat ----------
async function chat({ target, system, prompt }) {
  const base = target === 'cloud' ? CLOUD_URL : LOCAL_URL;
  if (!base) throw Object.assign(new Error('Cloud gateway URL not configured'), { code: 400 });
  // The label is derived from the content here; the client cannot set it.
  const detected = classify(prompt);
  const dataClass = detected.class;
  const headers = { 'content-type': 'application/json', 'api-key': API_KEY };
  if (dataClass) headers['x-data-class'] = dataClass;
  const messages = [];
  if (system) messages.push({ role: 'system', content: String(system) });
  messages.push({ role: 'user', content: String(prompt ?? '') });
  const t0 = performance.now();
  let r;
  try {
    r = await fetch(base + API_PATH, {
      method: 'POST', headers, signal: AbortSignal.timeout(180_000),
      body: JSON.stringify({ model: 'auto', messages, max_tokens: 400, temperature: 0.2 }),
    });
  } catch (e) {
    return { status: 0, seconds: (performance.now() - t0) / 1000, target, detected, headers: {}, answer: `Gateway not reachable: ${e.cause?.code ?? e.message}`, hops: hops(target, {}) };
  }
  const seconds = (performance.now() - t0) / 1000;
  const text = await r.text();
  let body = null;
  try { body = JSON.parse(text); } catch { /* non-JSON error body */ }
  const h = {};
  for (const [k, v] of r.headers) if (k.startsWith('x-citadel-')) h[k] = v;
  const answer = body?.choices?.[0]?.message?.content ?? body?.error?.message ?? body?.message ?? text;
  return { status: r.status, seconds, target, detected, headers: h, model: h['x-citadel-model'] || body?.model || '', answer, hops: hops(target, h) };
}

// Path derived from the gateway decision headers (what the gateway reports, not a network trace).
function hops(target, h) {
  const route = h['x-citadel-route'] || '';
  const out = [target === 'cloud' ? 'Cloud app' : CLIENT_LABEL];
  out.push(target === 'cloud' ? `Managed gateway (Azure ${ZONE.controlPlane})` : 'Self-hosted gateway spital-rz-gateway');
  if (!route) out.push('Refused / no backend reached');
  else if (route === 'local') out.push('Local model (hospital data centre)');
  else if (route.includes('ch-north')) out.push(`Azure OpenAI (${ZONE.C2})`);
  else if (route.includes('eu')) out.push(`Azure OpenAI (${ZONE.C0})`);
  else out.push(route);
  return out;
}

// ---------- telemetry (Log Analytics) ----------
let spToken = { value: '', exp: 0 };
async function laToken() {
  if (SP.tenant && SP.id && SP.secret) {
    if (spToken.value && Date.now() < spToken.exp) return spToken.value;
    const r = await fetch(`https://login.microsoftonline.com/${SP.tenant}/oauth2/v2.0/token`, {
      method: 'POST',
      body: new URLSearchParams({ grant_type: 'client_credentials', client_id: SP.id, client_secret: SP.secret, scope: 'https://api.loganalytics.io/.default' }),
    });
    const j = await r.json();
    if (!j.access_token) throw new Error('Token request failed: ' + (j.error_description || j.error));
    spToken = { value: j.access_token, exp: Date.now() + (j.expires_in - 120) * 1000 };
    return spToken.value;
  }
  if (ACA_IDENTITY.endpoint) {
    if (spToken.value && Date.now() < spToken.exp) return spToken.value;
    const r = await fetch(`${ACA_IDENTITY.endpoint}?resource=${encodeURIComponent('https://api.loganalytics.io')}&api-version=2019-08-01`, {
      headers: { 'X-IDENTITY-HEADER': ACA_IDENTITY.header }, signal: AbortSignal.timeout(8000),
    });
    const j = await r.json();
    if (!j.access_token) throw new Error('Managed identity token request failed: ' + (j.error_description || j.error || r.status));
    spToken = { value: j.access_token, exp: Number(j.expires_on) * 1000 - 300_000 };
    return spToken.value;
  }
  if (LA_IMDS_URL) {
    if (spToken.value && Date.now() < spToken.exp) return spToken.value;
    const r = await fetch(`${LA_IMDS_URL}?api-version=2018-02-01&resource=${encodeURIComponent('https://api.loganalytics.io')}`, { signal: AbortSignal.timeout(8000) });
    const j = await r.json();
    if (!j.access_token) throw new Error('Managed identity token request failed: ' + (j.error_description || j.error || r.status));
    spToken = { value: j.access_token, exp: Date.now() + (Number(j.expires_in) - 300) * 1000 };
    return spToken.value;
  }
  try { return (await readFile(TOKEN_FILE, 'utf8')).trim(); } catch { return ''; }
}

async function telemetry(requestId) {
  if (!LAW_ID) throw Object.assign(new Error('LAW_CUSTOMER_ID not configured'), { code: 503 });
  const token = await laToken();
  if (!token) throw Object.assign(new Error('No Log Analytics token (see frontend/README.md)'), { code: 503 });
  const filter = requestId ? `| where tostring(Properties["citadel.request-id"]) == "${requestId}"` : '| where TimeGenerated > ago(1h)';
  const query = `AppTraces ${filter}
| extend decision = tostring(Properties["citadel.decision"])
| where isnotempty(decision)
| project TimeGenerated, decision, declared = tostring(Properties["citadel.declared"]), class = tostring(Properties["citadel.class"]),
          reason = tostring(Properties["citadel.reason"]), route = tostring(Properties["citadel.route"]), model = tostring(Properties["citadel.model"]),
          gateway = tostring(Properties["citadel.gateway"]), caller = tostring(Properties["citadel.caller"]), requestId = tostring(Properties["citadel.request-id"])
| order by TimeGenerated desc | take 20`;
  const r = await fetch(`https://api.loganalytics.io/v1/workspaces/${LAW_ID}/query`, {
    method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' }, body: JSON.stringify({ query }),
  });
  const j = await r.json();
  if (!r.ok) throw Object.assign(new Error(j.error?.message || `Log Analytics HTTP ${r.status}`), { code: 502 });
  const t = j.tables?.[0];
  const cols = (t?.columns ?? []).map((c) => c.name);
  return (t?.rows ?? []).map((row) => Object.fromEntries(row.map((v, i) => [cols[i], v])));
}

// ---------- server ----------
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css' };

const digest = (s) => createHash('sha256').update(String(s)).digest();
const same = (a, b) => timingSafeEqual(digest(a), digest(b));
function authorized(req) {
  if (!AUTH.pass) return true;
  const h = req.headers.authorization || '';
  if (!h.startsWith('Basic ')) return false;
  const [u, ...rest] = Buffer.from(h.slice(6), 'base64').toString('utf8').split(':');
  const userOk = same(u, AUTH.user);
  const passOk = same(rest.join(':'), AUTH.pass);
  return userOk && passOk;
}

http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x');
  try {
    if (url.pathname === '/healthz') { res.writeHead(200, { 'content-type': 'text/plain' }); return res.end('ok'); }
    if (!authorized(req)) {
      await new Promise((r) => setTimeout(r, 800)); // slows down password guessing
      res.writeHead(401, { 'www-authenticate': 'Basic realm="Hybrid AI Citadel Demo", charset="UTF-8"', 'content-type': 'text/plain' });
      return res.end('Authentication required');
    }
    if (req.method === 'GET' && url.pathname === '/api/config') {
      return json(res, 200, { cloud: Boolean(CLOUD_URL), telemetry: Boolean(LAW_ID), keyConfigured: Boolean(API_KEY), zones: ZONE });
    }
    if (req.method === 'POST' && url.pathname === '/api/chat') {
      if (!API_KEY) return json(res, 500, { error: 'KEY_KLINIK not configured' });
      return json(res, 200, await chat(JSON.parse(await readBody(req))));
    }
    if (req.method === 'GET' && url.pathname === '/api/telemetry') {
      const id = url.searchParams.get('requestId') || '';
      if (id && !GUID.test(id)) return json(res, 400, { error: 'Invalid requestId' });
      return json(res, 200, { rows: await telemetry(id) });
    }
    if (req.method === 'GET') {
      const file = url.pathname === '/' ? 'index.html' : path.basename(url.pathname);
      const data = await readFile(path.join(PUBLIC_DIR, file));
      res.writeHead(200, { 'content-type': MIME[path.extname(file)] || 'application/octet-stream' });
      return res.end(data);
    }
    json(res, 404, { error: 'Not found' });
  } catch (e) {
    if (e.code === 'ENOENT') return json(res, 404, { error: 'Not found' });
    json(res, Number.isInteger(e.code) ? e.code : 500, { error: e.message });
  }
}).listen(PORT, () => console.log(`Citadel frontend on :${PORT} (local=${LOCAL_URL}, cloud=${CLOUD_URL || 'n/a'}, telemetry=${Boolean(LAW_ID)})`));
