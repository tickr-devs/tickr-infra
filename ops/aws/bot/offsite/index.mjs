// The off-server alarm (offsite.tf): runs in AWS when the alarm tickr-bot-heartbeat goes to ALARM
// (the bot server stopped sending its heartbeat), since nothing on a server that is down can tell
// anyone. It sends what the bot's watchdog last left in the S3 object (tickr-bot
// runtime/offsite.py): one Telegram message, and every ready APNs push as it is (the alert push to
// each device, the Live Activity's red silent-bot alarm while one is live, to each update token
// and once to each broadcast channel the card listens on: `channel_pushes`). The only change to a
// push: a Live Activity's aps.timestamp becomes this send time, since iOS drops an update older
// than the one it shows. No push from a file older than MAX_AGE_SECONDS (a watchdog that stopped
// before the server left tokens and content that may be stale) and none to a token past its
// expires_at; Telegram goes out either way. One attempt per message, never retried: offsite.tf
// turns off Lambda's own retries, and every call has a deadline (SEND_SECONDS; at most three run
// one after another, below the function's timeout), so a host that never answers is logged as a
// timeout and the run still ends with its log line.
//
// Never logs a token, a key or a message text: only counts, HTTP statuses and Apple's reason word.
// Node's own http2 and crypto: no package to install or pin.

import { connect } from "node:http2";
import { createPrivateKey, sign } from "node:crypto";
import { GetObjectCommand, S3Client } from "@aws-sdk/client-s3";
import { GetSecretValueCommand, SecretsManagerClient } from "@aws-sdk/client-secrets-manager";

// Version of the file's layout this function reads (tickr-bot runtime/offsite.py FILE_VERSION).
const FILE_VERSION = 1;
// The secrets' variable names, the bot's own (tickr-bot config/bot.toml [alerts]).
const APNS_KEY_ID = "TICKR_APNS_KEY_ID";
const APNS_TEAM_ID = "TICKR_APNS_TEAM_ID";
const APNS_KEY = "TICKR_APNS_KEY";
const TELEGRAM_TOKEN = "TICKR_TELEGRAM_BOT_TOKEN";
const TELEGRAM_CHAT = "TICKR_TELEGRAM_CHAT_ID";
// Apple's and Telegram's fixed parts of the requests.
const TELEGRAM_URL = "https://api.telegram.org/bot";
const LIVE_ACTIVITY = "liveactivity";
// Apple, "Sending broadcast push notification requests to APNs": a channel push goes to this path
// plus the bundle id, names its channel in apns-channel-id and is sent once (expiration 0).
const BROADCAST_PATH = "/4/broadcasts/apps/";
const CHANNEL_ID = /^[A-Za-z0-9+/=_-]+$/;
const BUNDLE_ID = /^[A-Za-z0-9.-]+$/;
// Apple's two APNs hosts: the provider token goes to no other host a file names.
const APNS_HOSTS = new Set(["api.push.apple.com", "api.sandbox.push.apple.com"]);
const MILLISECONDS = 1000;

const env = (name) => {
  const value = process.env[name];
  if (!value) throw new Error(`missing environment variable ${name}`);
  return value;
};

const s3 = new S3Client({});
const secrets = new SecretsManagerClient({});

async function secret(id) {
  const answer = await secrets.send(new GetSecretValueCommand({ SecretId: id }),
    { abortSignal: AbortSignal.timeout(deadline()) });
  return JSON.parse(answer.SecretString);
}

const deadline = () => Number(env("SEND_SECONDS")) * MILLISECONDS;

class FileRefused extends Error {
  constructor(cause) {
    super(cause);
    this.name = "FileRefused";
  }
}

const filled = (value) => typeof value === "string" && value.length > 0;

// The file as tickr-bot runtime/offsite.py writes it, or FileRefused: then the fallback text goes
// out and no push.
function checked(doc) {
  if (doc?.version !== FILE_VERSION) throw new FileRefused("version");
  if (!filled(doc.telegram_text)) throw new FileRefused("telegram_text");
  if (!Number.isInteger(doc.written_at)) throw new FileRefused("written_at");
  if (!Array.isArray(doc.pushes)) throw new FileRefused("pushes");
  for (const push of doc.pushes) {
    const fields = [push?.token, push?.topic, push?.push_type, push?.priority, push?.payload];
    if (!fields.every(filled) || !APNS_HOSTS.has(push.host)) throw new FileRefused("push");
    if (push.expires_at !== null && !Number.isInteger(push.expires_at)) throw new FileRefused("expires_at");
  }
  // Written by a later bot than the first layout: a file without the key has no channel push; a
  // key that is there but not a list is refused.
  const channels = doc.channel_pushes === undefined ? [] : doc.channel_pushes;
  if (!Array.isArray(channels)) throw new FileRefused("channel_pushes");
  for (const push of channels) {
    const fields = [push?.bundle, push?.channel, push?.push_type, push?.priority, push?.payload];
    if (!fields.every(filled) || !APNS_HOSTS.has(push.host) || push.push_type !== LIVE_ACTIVITY
        || !CHANNEL_ID.test(push.channel) || !BUNDLE_ID.test(push.bundle)) {
      throw new FileRefused("channel_push");
    }
  }
  doc.channel_pushes = channels;
  return doc;
}

// One deadline for the request and the read of its body.
async function file() {
  const abortSignal = AbortSignal.timeout(deadline());
  const answer = await s3.send(new GetObjectCommand({ Bucket: env("BUCKET"), Key: env("OBJECT") }),
    { abortSignal });
  const body = await Promise.race([answer.Body.transformToString(), new Promise((_, reject) => {
    abortSignal.addEventListener("abort", () => reject(abortSignal.reason));
  })]);
  return checked(JSON.parse(body));
}

const base64url = (data) => Buffer.from(data).toString("base64url");

// The provider token: ES256 JWT {alg, kid} {iss, iat}, signed with the .p8 key (base64 of its PEM).
function providerToken(apns, now) {
  const key = createPrivateKey(Buffer.from(apns[APNS_KEY], "base64").toString("utf8"));
  const head = base64url(JSON.stringify({ alg: "ES256", kid: apns[APNS_KEY_ID] }));
  const claims = base64url(JSON.stringify({ iss: apns[APNS_TEAM_ID], iat: now }));
  const signature = sign("sha256", Buffer.from(`${head}.${claims}`), { key, dsaEncoding: "ieee-p1363" });
  return `${head}.${claims}.${base64url(signature)}`;
}

function payload(push, now) {
  const body = JSON.parse(Buffer.from(push.payload, "base64").toString("utf8"));
  if (push.push_type === LIVE_ACTIVITY) body.aps.timestamp = now;
  return JSON.stringify(body);
}

// One push; resolves to "200", "<status> <reason>" or "error <cause>", never rejects.
function send(session, push, jwt, now) {
  let body;
  try {
    body = payload(push, now);
  } catch {
    return Promise.resolve("error payload");
  }
  // A channel push (from `channel_pushes`) or a device push (from `pushes`), told by its list.
  const headers = push.broadcast ? {
    ":method": "POST",
    ":path": `${BROADCAST_PATH}${push.bundle}`,
    authorization: `bearer ${jwt}`,
    "apns-channel-id": push.channel,
    "apns-push-type": push.push_type,
    "apns-priority": push.priority,
    "apns-expiration": "0",
  } : {
    ":method": "POST",
    ":path": `/3/device/${push.token}`,
    authorization: `bearer ${jwt}`,
    "apns-topic": push.topic,
    "apns-push-type": push.push_type,
    "apns-priority": push.priority,
  };
  return new Promise((resolve) => {
    const request = session.request(headers);
    let status = 0;
    let text = "";
    request.on("response", (headers) => { status = headers[":status"]; });
    request.on("data", (chunk) => { text += chunk; });
    request.on("end", () => {
      let reason = "";
      try { reason = JSON.parse(text).reason ?? ""; } catch { reason = ""; }
      resolve(status === 200 ? "200" : `${status} ${/^[A-Za-z]+$/.test(reason) ? reason : ""}`.trim());
    });
    request.on("error", (error) => resolve(`error ${error.code ?? "unknown"}`));
    request.setTimeout(deadline(), () => {
      resolve("error timeout");
      request.close();
    });
    request.end(body);
  });
}

async function pushAll(pushes, now) {
  if (pushes.length === 0) return [];
  const jwt = providerToken(await secret(env("APNS_SECRET")), now);
  // One HTTP/2 connection per host, all its pushes at once on it, both hosts at once.
  const hosts = [...new Set(pushes.map((push) => push.host))].map(async (host) => {
    const session = connect(`https://${host}`);
    session.on("error", () => {});
    try {
      const mine = pushes.filter((p) => p.host === host);
      const sent = await Promise.all(mine.map((push) => send(session, push, jwt, now)));
      return mine.map((push, i) => `${push.broadcast ? "channel " : ""}${push.push_type} ${sent[i]}`);
    } finally {
      session.destroy();
    }
  });
  return (await Promise.all(hosts)).flat();
}

async function telegram(text) {
  const values = await secret(env("TELEGRAM_SECRET"));
  const answer = await fetch(`${TELEGRAM_URL}${values[TELEGRAM_TOKEN]}/sendMessage`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    // No link preview: the text names tickr.bot, which Telegram would turn into a site card.
    body: JSON.stringify({
      chat_id: values[TELEGRAM_CHAT], text, link_preview_options: { is_disabled: true },
    }),
    signal: AbortSignal.timeout(deadline()),
  });
  return `telegram ${answer.status}`;
}

// The pushes still allowed now: none from a stale file, none to a token past its expires_at.
function allowed(doc, now, results) {
  const age = now - doc.written_at;
  if (age > Number(env("MAX_AGE_SECONDS"))) {
    results.push(`file stale ${age} s: no push`);
    return [];
  }
  const pushes = doc.pushes.filter((push) => push.expires_at == null || push.expires_at > now);
  if (pushes.length < doc.pushes.length) results.push(`expired ${doc.pushes.length - pushes.length}`);
  // The list an entry came from decides how it is sent, never a field the file wrote.
  return [
    ...pushes.map((push) => ({ ...push, broadcast: false })),
    ...doc.channel_pushes.map((push) => ({ ...push, broadcast: true })),
  ];
}

export async function handler(event) {
  const alarms = (event.Records ?? []).map((record) => JSON.parse(record.Sns.Message));
  if (!alarms.some((a) => a.AlarmName === env("ALARM") && a.NewStateValue === "ALARM")) {
    return { sent: false };
  }
  const now = Math.floor(Date.now() / MILLISECONDS);
  let doc = { telegram_text: env("FALLBACK_TEXT"), pushes: [], channel_pushes: [] };
  const results = [];
  try {
    doc = await file();
  } catch (error) {
    // No pushes without the file, but Telegram still goes out with the fallback text.
    results.push(`file ${error.name}${error instanceof FileRefused ? ` ${error.message}` : ""}`);
  }
  const pushes = doc.pushes.length + doc.channel_pushes.length > 0 ? allowed(doc, now, results) : [];
  const outcomes = await Promise.allSettled([telegram(doc.telegram_text), pushAll(pushes, now)]);
  for (const outcome of outcomes) {
    if (outcome.status === "fulfilled") results.push(...[outcome.value].flat());
    else results.push(`failed ${outcome.reason?.name ?? "Error"}`);
  }
  console.log(JSON.stringify({ alarm: env("ALARM"), results }));
  return { sent: true, results };
}
