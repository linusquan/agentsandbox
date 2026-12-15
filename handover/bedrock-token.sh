#!/usr/bin/env bash
# 用当前 AWS 登录（SSO / profile）生成 Bedrock short-term API key（最长 12 小时），写进 k8s Secret。
# 不打印 token。过期后重新跑一次即可；Secret 更新后 egress gateway 会缓存一小会儿再生效，不需要重建 Agent。
# 用法: aws sso login --profile <p>; export AWS_PROFILE=<p> AWS_REGION=<region>; bash bedrock-token.sh
set -euo pipefail
: "${AWS_REGION:?先 export AWS_REGION，token 只在生成它的 region 可用}"
python3 -m pip install -q --user aws-bedrock-token-generator
TOKEN=$(python3 -c 'from aws_bedrock_token_generator import provide_token; print(provide_token(), end="")')
printf %s "$TOKEN" | kubectl create secret generic bedrock-credentials -n kagent \
  --from-file=AWS_BEARER_TOKEN_BEDROCK=/dev/stdin --dry-run=client -o yaml | kubectl apply -f -
echo "bedrock-credentials 已更新（token 长度 ${#TOKEN}，region $AWS_REGION）"
