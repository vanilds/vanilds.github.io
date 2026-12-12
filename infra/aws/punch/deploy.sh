#!/usr/bin/env bash
# Punch fan game leaderboard API: DynamoDB table + Lambda function URL.
# Run in AWS CloudShell (us-east-1) from a clone of this repo. Idempotent: run again to update the code.
#   git clone --depth 1 -b <branch> https://github.com/vanilds/vanilds.github.io && bash vanilds.github.io/infra/aws/punch/deploy.sh
set -euo pipefail

REGION="${AWS_REGION:-us-east-1}"
TABLE="punch-runs"
FN="punch-api"
ROLE="punch-api-role"
ORIGINS='["https://vanilds.github.io","https://creditdesk.duckdns.org"]'
TAGS_KV="Project=punch"
HERE="$(cd "$(dirname "$0")" && pwd)"
export AWS_REGION="$REGION" AWS_PAGER=""
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
TABLE_ARN="arn:aws:dynamodb:${REGION}:${ACCOUNT}:table/${TABLE}"

echo "== DynamoDB table ${TABLE}"
if ! aws dynamodb describe-table --table-name "$TABLE" >/dev/null 2>&1; then
  aws dynamodb create-table --table-name "$TABLE" --billing-mode PAY_PER_REQUEST \
    --attribute-definitions AttributeName=pk,AttributeType=S AttributeName=sk,AttributeType=S \
                            AttributeName=fk,AttributeType=S AttributeName=mpk,AttributeType=S \
    --key-schema AttributeName=pk,KeyType=HASH AttributeName=sk,KeyType=RANGE \
    --global-secondary-indexes '[
      {"IndexName":"fastest","KeySchema":[{"AttributeName":"pk","KeyType":"HASH"},{"AttributeName":"fk","KeyType":"RANGE"}],"Projection":{"ProjectionType":"ALL"}},
      {"IndexName":"messages","KeySchema":[{"AttributeName":"mpk","KeyType":"HASH"},{"AttributeName":"sk","KeyType":"RANGE"}],"Projection":{"ProjectionType":"ALL"}}]' \
    --tags Key=Project,Value=punch >/dev/null
  aws dynamodb wait table-exists --table-name "$TABLE"
fi
aws dynamodb update-time-to-live --table-name "$TABLE" \
  --time-to-live-specification Enabled=true,AttributeName=ttl >/dev/null 2>&1 || true   # already enabled → error, ignore

echo "== IAM role ${ROLE}"
if ! aws iam get-role --role-name "$ROLE" >/dev/null 2>&1; then
  aws iam create-role --role-name "$ROLE" --tags Key=Project,Value=punch \
    --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"lambda.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
  aws iam attach-role-policy --role-name "$ROLE" --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
  NEW_ROLE=1
fi
aws iam put-role-policy --role-name "$ROLE" --policy-name punch-table --policy-document "{
  \"Version\":\"2012-10-17\",
  \"Statement\":[{\"Effect\":\"Allow\",\"Action\":[\"dynamodb:Query\",\"dynamodb:PutItem\",\"dynamodb:UpdateItem\"],
  \"Resource\":[\"${TABLE_ARN}\",\"${TABLE_ARN}/index/*\"]}]}"
ROLE_ARN="$(aws iam get-role --role-name "$ROLE" --query Role.Arn --output text)"
[ "${NEW_ROLE:-0}" = 1 ] && { echo "   waiting for the new role to propagate…"; sleep 12; }

echo "== Lambda ${FN}"
ZIP="$(mktemp -d)/punch-api.zip"
(cd "$HERE/lambda" && zip -q -j "$ZIP" index.mjs)
ENV="Variables={TABLE_NAME=${TABLE}}"
if aws lambda get-function --function-name "$FN" >/dev/null 2>&1; then
  aws lambda update-function-code --function-name "$FN" --zip-file "fileb://$ZIP" >/dev/null
  aws lambda wait function-updated-v2 --function-name "$FN"
  aws lambda update-function-configuration --function-name "$FN" --environment "$ENV" >/dev/null
else
  aws lambda create-function --function-name "$FN" --runtime nodejs22.x --architectures arm64 \
    --handler index.handler --role "$ROLE_ARN" --zip-file "fileb://$ZIP" \
    --memory-size 256 --timeout 6 --environment "$ENV" --tags "$TAGS_KV" >/dev/null
  aws lambda wait function-active-v2 --function-name "$FN"
fi
aws lambda wait function-updated-v2 --function-name "$FN"

echo "== Function URL (public, CORS only for the portfolio)"
CORS="{\"AllowOrigins\":${ORIGINS},\"AllowMethods\":[\"GET\",\"POST\"],\"AllowHeaders\":[\"content-type\"],\"MaxAge\":86400}"
if aws lambda get-function-url-config --function-name "$FN" >/dev/null 2>&1; then
  aws lambda update-function-url-config --function-name "$FN" --cors "$CORS" >/dev/null
else
  aws lambda create-function-url-config --function-name "$FN" --auth-type NONE --cors "$CORS" >/dev/null
fi
# Since Oct 2025 a public function URL needs both statements.
POLICY="$(aws lambda get-policy --function-name "$FN" --query Policy --output text 2>/dev/null || true)"
if ! grep -q FunctionURLAllowPublicAccess <<<"$POLICY"; then
  aws lambda add-permission --function-name "$FN" --statement-id FunctionURLAllowPublicAccess \
    --action lambda:InvokeFunctionUrl --principal '*' --function-url-auth-type NONE >/dev/null
fi
if ! grep -q FunctionURLInvokeAllowPublicAccess <<<"$POLICY"; then
  aws lambda add-permission --function-name "$FN" --statement-id FunctionURLInvokeAllowPublicAccess \
    --action lambda:InvokeFunction --principal '*' --invoked-via-function-url >/dev/null
fi

URL="$(aws lambda get-function-url-config --function-name "$FN" --query FunctionUrl --output text)"
echo "== Smoke test"
curl -fsS "$URL" | head -c 300; echo
echo
echo "Done. Leaderboard API: $URL"
echo "Put this URL in PUNCH_API at the top of the ranking section of web/projects/shell/public/punch/index.html."
