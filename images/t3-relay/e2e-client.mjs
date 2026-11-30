// ADR-038 second client for the smoke's end-to-end check. Signed in to the
// same Pocket ID account (ID token in ID_TOKEN_FILE), it lists environments
// through the relay, connects to ENV_ID the way the apps do (relay DPoP token,
// relay connect, environment /oauth/token) and opens a project there.
// Prints only check lines; never tokens, credentials or keys. Node 22+.
import { readFileSync, writeFileSync } from "node:fs";
import { randomUUID, webcrypto } from "node:crypto";

const { RELAY_URL, ENV_ID, PROJECT_ROOT, ID_TOKEN_FILE, OUT_DIR } = process.env;
const relay = RELAY_URL.replace(/\/+$/, "");
const idToken = readFileSync(ID_TOKEN_FILE, "utf8").trim();
const subtle = webcrypto.subtle;
const b64u = (bytes) => Buffer.from(bytes).toString("base64url");
const enc = (value) => b64u(Buffer.from(JSON.stringify(value)));
const sha256 = async (text) => b64u(new Uint8Array(await subtle.digest("SHA-256", Buffer.from(text))));
const save = (name, value) => writeFileSync(`${OUT_DIR}/${name}`, `${JSON.stringify(value, null, 2)}\n`);
const report = (name, status, detail) => console.log(`${name} ${status} ${detail}`);

// RFC 9449 proof with one P-256 key per run (packages/client-runtime/src/relay/dpopProof.ts).
const key = await subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
const { kty, crv, x, y } = await subtle.exportKey("jwk", key.publicKey);
const jwk = { kty, crv, x, y };
const thumbprint = await sha256(JSON.stringify({ crv, kty, x, y }));
async function proof(method, url, accessToken) {
  const htu = new URL(url);
  htu.search = "";
  htu.hash = "";
  const header = enc({ typ: "dpop+jwt", alg: "ES256", jwk });
  const payload = enc({
    htm: method,
    htu: htu.toString(),
    jti: randomUUID(),
    iat: Math.floor(Date.now() / 1000),
    ...(accessToken ? { ath: await sha256(accessToken) } : {}),
  });
  const signature = await subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key.privateKey, Buffer.from(`${header}.${payload}`));
  return `${header}.${payload}.${b64u(new Uint8Array(signature))}`;
}
async function call(method, url, { headers = {}, form, json, accessToken } = {}) {
  const init = { method, headers: { ...headers }, redirect: "manual", signal: AbortSignal.timeout(30_000) };
  if (accessToken) {
    init.headers.authorization = `DPoP ${accessToken}`;
    init.headers.dpop = await proof(method, url, accessToken);
  }
  if (form) init.body = new URLSearchParams(form);
  if (json) {
    init.headers["content-type"] = "application/json";
    init.body = JSON.stringify(json);
  }
  const response = await fetch(url, init);
  const text = await response.text();
  let body = null;
  try { body = JSON.parse(text); } catch {}
  return { status: response.status, body };
}
const reason = (r) => `HTTP ${r.status}${r.body?.reason ? ` ${r.body.reason}` : r.body?._tag ? ` ${r.body._tag}` : ""}`;

let visible = false;
let failed = false;
try {
  // env-visible-to-second-client: GET /v1/environments with the ID token as bearer.
  const list = await call("GET", `${relay}/v1/environments`, { headers: { authorization: `Bearer ${idToken}` } });
  const environments = list.body?.environments ?? [];
  save("e2e-environments.json", environments.map(({ environmentId, label, endpoint, linkedAt }) => ({ environmentId, label, endpoint, linkedAt })));
  const env = environments.find((e) => e.environmentId === ENV_ID);
  visible = list.status === 200 && env?.endpoint?.providerKind === "t3_relay" && env.endpoint.httpBaseUrl.startsWith(`${relay}/env/`);
  report("env-visible-to-second-client", visible ? "PASS" : "FAIL",
    visible ? "listed with its relay channel endpoint" : `${reason(list)} listed=${Boolean(env)} kind=${env?.endpoint?.providerKind ?? "-"}`);
  if (!visible) throw new Error("not visible");

  // env-connect: relay DPoP token -> relay connect -> environment token -> projects.
  const tokenUrl = `${relay}/v1/client/dpop-token`;
  const relayToken = await call("POST", tokenUrl, {
    headers: { dpop: await proof("POST", tokenUrl) },
    form: {
      grant_type: "urn:ietf:params:oauth:grant-type:token-exchange",
      subject_token: idToken,
      subject_token_type: "urn:ietf:params:oauth:token-type:jwt",
      requested_token_type: "urn:ietf:params:oauth:token-type:access_token",
      resource: relay,
      scope: "environment:connect",
      client_id: "t3-web",
    },
  });
  if (relayToken.status !== 200) throw new Error(`relay token ${reason(relayToken)}`);
  const connectUrl = `${relay}/v1/environments/${encodeURIComponent(ENV_ID)}/connect`;
  const connected = await call("POST", connectUrl, {
    accessToken: relayToken.body.access_token,
    json: { clientProofKeyThumbprint: thumbprint },
  });
  if (connected.status !== 200) throw new Error(`relay connect ${reason(connected)}`);
  const base = connected.body.endpoint.httpBaseUrl;
  const envTokenUrl = new URL("oauth/token", base).toString();
  const envToken = await call("POST", envTokenUrl, {
    headers: { dpop: await proof("POST", envTokenUrl) },
    form: {
      grant_type: "urn:ietf:params:oauth:grant-type:token-exchange",
      subject_token: connected.body.credential,
      subject_token_type: "urn:t3:params:oauth:token-type:environment-bootstrap",
      requested_token_type: "urn:ietf:params:oauth:token-type:access_token",
      client_label: "t3-relay smoke",
    },
  });
  if (envToken.status !== 200) throw new Error(`environment token ${reason(envToken)}`);
  const accessToken = envToken.body.access_token;
  const projectId = randomUUID();
  const created = await call("POST", new URL("api/projects/mutate", base).toString(), {
    accessToken,
    json: { type: "project.create", commandId: randomUUID(), projectId, title: "t3-relay-e2e", workspaceRoot: PROJECT_ROOT, createWorkspaceRootIfMissing: true },
  });
  const projects = await call("GET", new URL("api/projects", base).toString(), { accessToken });
  const shell = await call("GET", new URL("api/orchestration/shell", base).toString(), { accessToken });
  const listed = (projects.body?.projects ?? []).filter((p) => p.id === projectId || p.projectId === projectId);
  save("e2e-open-project.json", {
    scope: envToken.body.scope,
    create: created.status,
    projects: projects.status,
    projectListed: listed.length === 1,
    projectTitle: listed[0]?.title ?? null,
    shellSnapshot: shell.status,
    shellKeys: shell.body ? Object.keys(shell.body).sort() : [],
  });
  // Project create+list proves DPoP connect. Orchestration/shell is extra
  // host API (often 400 with no snapshot yet); record it, do not fail on it.
  const ok = created.status === 200 && projects.status === 200 && listed.length === 1;
  report("env-connect", ok ? "PASS" : "FAIL",
    ok ? "connected through the relay and opened a project" : `create=${created.status} projects=${projects.status} listed=${listed.length} shell=${shell.status}`);
  if (ok) {
    await call("POST", new URL("api/projects/mutate", base).toString(), {
      accessToken,
      json: { type: "project.delete", commandId: randomUUID(), projectId, force: true },
    });
  } else failed = true;
} catch (error) {
  if (visible) report("env-connect", "FAIL", String(error.message).slice(0, 200));
  failed = true;
}
process.exit(failed ? 1 : 0);
