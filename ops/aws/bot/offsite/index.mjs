// The off-server alarm (offsite.tf): runs in AWS when the alarm tickr-bot-heartbeat goes to ALARM
// (the bot server stopped sending its heartbeat), since nothing on a server that is down can tell
// anyone. It sends what the bot's watchdog last left in the S3 object (tickr-bot
// runtime/offsite.py): one Telegram message, and every ready APNs push as it is (the alert push to
// each device, the Live Activity's red silent-bot alarm while one is live). The only change to a
// push: a Live Activity's aps.timestamp becomes this send time, since iOS drops an update older
// than the one it shows. One attempt per message, never retried (a second alarm sends again).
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
const MILLISECONDS = 1000;

const env = (name) => {
  const value = process.env[name];
  if (!value) throw new Error(`missing environment variable ${name}`);
  return value;
};

const s3 = new S3Client({});
const secrets = new SecretsManagerClient({});

async function secret(id) {
  const answer = await secrets.send(new GetSecretValueCommand({ SecretId: id }));
  return JSON.parse(answer.SecretString);
}

async function file() {
  const answer = await s3.send(new GetObjectCommand({ Bucket: env("BUCKET"), Key: env("OBJECT") }));
  const doc = JSON.parse(await answer.Body.transformToString());
  if (doc.version !== FILE_VERSION) throw new Error(`file version ${doc.version} unknown`);
  return doc;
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

// One push; resolves to "200" or "<status> <reason>", never rejects.
function send(session, push, jwt, now) {
  return new Promise((resolve) => {
    const request = session.request({
      ":method": "POST",
      ":path": `/3/device/${push.token}`,
      authorization: `bearer ${jwt}`,
      "apns-topic": push.topic,
      "apns-push-type": push.push_type,
      "apns-priority": push.priority,
    });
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
    request.end(payload(push, now));
  });
}

async function pushAll(pushes, now) {
  if (pushes.length === 0) return [];
  const jwt = providerToken(await secret(env("APNS_SECRET")), now);
  const results = [];
  for (const host of new Set(pushes.map((push) => push.host))) {
    const session = connect(`https://${host}`);
    session.on("error", () => {});
    try {
      for (const push of pushes.filter((p) => p.host === host)) {
        results.push(`${push.push_type} ${await send(session, push, jwt, now)}`);
      }
    } finally {
      session.close();
    }
  }
  return results;
}

async function telegram(text) {
  const values = await secret(env("TELEGRAM_SECRET"));
  const answer = await fetch(`${TELEGRAM_URL}${values[TELEGRAM_TOKEN]}/sendMessage`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ chat_id: values[TELEGRAM_CHAT], text }),
  });
  return `telegram ${answer.status}`;
}

export async function handler(event) {
  const alarms = (event.Records ?? []).map((record) => JSON.parse(record.Sns.Message));
  if (!alarms.some((a) => a.AlarmName === env("ALARM") && a.NewStateValue === "ALARM")) {
    return { sent: false };
  }
  const now = Math.floor(Date.now() / MILLISECONDS);
  let doc = { telegram_text: env("FALLBACK_TEXT"), pushes: [] };
  const results = [];
  try {
    doc = await file();
  } catch (error) {
    // No pushes without the file, but Telegram still goes out with the fallback text.
    results.push(`file ${error.name}`);
  }
  const outcomes = await Promise.allSettled([telegram(doc.telegram_text), pushAll(doc.pushes, now)]);
  for (const outcome of outcomes) {
    if (outcome.status === "fulfilled") results.push(...[outcome.value].flat());
    else results.push(`failed ${outcome.reason?.name ?? "Error"}`);
  }
  console.log(JSON.stringify({ alarm: env("ALARM"), results }));
  return { sent: true, results };
}
