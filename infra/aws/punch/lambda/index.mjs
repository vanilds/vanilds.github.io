// Punch fan game — leaderboard + players' messages.
// Lambda (Node.js, function URL) in front of one DynamoDB table:
//   runs:   pk = "RUN", sk = "<created_at>#<id>"            → first to finish (ascending)
//   GSI fastest:  pk + fk = "<time_ms>#<99-lights>#<created_at>" → fastest (ascending)
//   GSI messages: mpk = "MSG" (only runs with a message) + sk → newest messages
//   rate limit: pk = "IP#<hash>", sk = "<window>", counter with TTL (raw IPs are never stored)
import { DynamoDBClient } from '@aws-sdk/client-dynamodb';
import { DynamoDBDocumentClient, PutCommand, QueryCommand, UpdateCommand } from '@aws-sdk/lib-dynamodb';
import { createHash, randomUUID } from 'node:crypto';

const TABLE = process.env.TABLE_NAME || 'punch-runs';
const MAX_POSTS = Number(process.env.MAX_POSTS_PER_WINDOW || 5);
const WINDOW_S = 600;
const ddb = DynamoDBDocumentClient.from(
  new DynamoDBClient(process.env.DDB_ENDPOINT ? { endpoint: process.env.DDB_ENDPOINT } : {}),
  { marshallOptions: { removeUndefinedValues: true } }
);

const json = (statusCode, body, headers = {}) => ({
  statusCode,
  headers: { 'content-type': 'application/json; charset=utf-8', ...headers },
  body: JSON.stringify(body)
});
const clean = v => (typeof v === 'string' ? v.replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, '').trim() : '');
const int = (v, min, max) => (Number.isInteger(v) && v >= min && v <= max ? v : null);
const out = i => ({ id: i.id, name: i.name, message: i.message ?? null, time_ms: i.time_ms, lights: i.lights, created_at: i.created_at });
const rankKey = (time_ms, lights, created_at) => `${String(time_ms).padStart(8, '0')}#${String(99 - lights).padStart(2, '0')}#${created_at}`;

async function board() {
  const [fast, first, msgs] = await Promise.all([
    ddb.send(new QueryCommand({ TableName: TABLE, IndexName: 'fastest', KeyConditionExpression: 'pk = :p', ExpressionAttributeValues: { ':p': 'RUN' }, Limit: 10 })),
    ddb.send(new QueryCommand({ TableName: TABLE, KeyConditionExpression: 'pk = :p', ExpressionAttributeValues: { ':p': 'RUN' }, Limit: 10 })),
    ddb.send(new QueryCommand({ TableName: TABLE, IndexName: 'messages', KeyConditionExpression: 'mpk = :m', ExpressionAttributeValues: { ':m': 'MSG' }, ScanIndexForward: false, Limit: 40 }))
  ]);
  return { fast: fast.Items.map(out), first: first.Items.map(out), msgs: msgs.Items.map(out) };
}

function parse(event) {
  if (!event.body || event.body.length > 4096) return null;
  try {
    return JSON.parse(event.isBase64Encoded ? Buffer.from(event.body, 'base64').toString('utf8') : event.body);
  } catch {
    return null;
  }
}

function validate(b) {
  if (!b || typeof b !== 'object') return null;
  const name = clean(b.name), message = clean(b.message);
  const run = {
    name,
    message: message || undefined,
    time_ms: int(b.time_ms, 20000, 7200000), // a real run takes 20 s or more
    lights: int(b.lights, 0, 29),
    hugs: int(b.hugs ?? 0, 0, 100000),
    lang: b.lang === 'en' ? 'en' : 'pt'
  };
  if (!name || [...name].length > 24 || [...message].length > 280) return null;
  if (run.time_ms === null || run.lights === null || run.hugs === null) return null;
  return run;
}

async function allowed(ip) {
  const now = Math.floor(Date.now() / 1000), win = Math.floor(now / WINDOW_S);
  const who = createHash('sha256').update(`${TABLE}:${ip}`).digest('hex').slice(0, 32);
  const r = await ddb.send(new UpdateCommand({
    TableName: TABLE,
    Key: { pk: `IP#${who}`, sk: String(win) },
    UpdateExpression: 'ADD n :one SET #ttl = :ttl',
    ExpressionAttributeNames: { '#ttl': 'ttl' },
    ExpressionAttributeValues: { ':one': 1, ':ttl': now + WINDOW_S * 2 },
    ReturnValues: 'UPDATED_NEW'
  }));
  return r.Attributes.n <= MAX_POSTS;
}

async function position(fk) {
  let count = 0, ExclusiveStartKey;
  do {
    const r = await ddb.send(new QueryCommand({
      TableName: TABLE, IndexName: 'fastest', Select: 'COUNT', ExclusiveStartKey,
      KeyConditionExpression: 'pk = :p AND fk < :k', ExpressionAttributeValues: { ':p': 'RUN', ':k': fk }
    }));
    count += r.Count; ExclusiveStartKey = r.LastEvaluatedKey;
  } while (ExclusiveStartKey);
  return count + 1;
}

export const handler = async event => {
  const method = event.requestContext?.http?.method;
  try {
    if (method === 'GET') return json(200, await board(), { 'cache-control': 'public, max-age=5' });
    if (method !== 'POST') return json(405, { error: 'method_not_allowed' });
    const run = validate(parse(event));
    if (!run) return json(400, { error: 'invalid_run' });
    if (!(await allowed(event.requestContext?.http?.sourceIp || 'unknown'))) return json(429, { error: 'too_many_runs' });
    const id = randomUUID(), created_at = new Date().toISOString(), fk = rankKey(run.time_ms, run.lights, created_at);
    await ddb.send(new PutCommand({
      TableName: TABLE,
      Item: { pk: 'RUN', sk: `${created_at}#${id}`, fk, mpk: run.message ? 'MSG' : undefined, id, created_at, ...run },
      ConditionExpression: 'attribute_not_exists(pk)'
    }));
    return json(201, { id, rank: await position(fk) });
  } catch (err) {
    console.error(JSON.stringify({ msg: 'punch-api error', method, error: String(err) }));
    return json(500, { error: 'internal' });
  }
};
