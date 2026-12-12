# Punch leaderboard API (AWS)

Leaderboard and players' messages for the fan game at `/punch/`
(`web/projects/shell/public/punch/index.html`).

- **DynamoDB** `punch-runs`, on-demand. Runs under `pk = RUN` (sort key = time of the run → "first to
  finish"), GSI `fastest` (time, then more lights), sparse GSI `messages` (only runs with a message).
- **Lambda** `punch-api` (Node.js 22, arm64) behind a public **function URL** — no API Gateway.
  `GET` → `{ fast, first, msgs }` (top 10 / first 10 / newest 40 messages); `POST` a run → `{ id, rank }`.
- Validation in the Lambda: name 1–24 chars, message ≤ 280, time ≥ 20 s, lights 0–29.
  Rate limit: 5 runs per 10 min per visitor (salted hash of the IP, counter with TTL; raw IPs are
  never stored). Messages are published immediately, without a content filter (owner's choice).
- CORS only for `https://vanilds.github.io` and `https://creditdesk.duckdns.org`.

## Deploy / update (CloudShell, us-east-1)

```bash
git clone --depth 1 https://github.com/vanilds/vanilds.github.io
bash vanilds.github.io/infra/aws/punch/deploy.sh
```

The script is idempotent (run it again to ship new Lambda code) and prints the function URL. Put it in
`PUNCH_API` at the top of the game's ranking section.

## Operate

- Remove a message or run: DynamoDB console → `punch-runs` → Explore items → delete the item.
- Logs: CloudWatch log group `/aws/lambda/punch-api`.
- Cost: pay per request — cents per month at fan-game traffic; covered by the account budget alerts.
- Tear down: `aws lambda delete-function --function-name punch-api && aws dynamodb delete-table --table-name punch-runs`
  (then the IAM role `punch-api-role`).
