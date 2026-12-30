#!/usr/bin/env bash
# Demo S3 (MinIO) for generated code: one private bucket and one user limited to that bucket.
# Safe to run again. Passwords stay in files with mode 600.
set -euo pipefail
cd "$(dirname "$0")"
umask 077
bucket=${1:-magi-code}
random() { openssl rand -hex 20; }
[[ -f .env.s3-root ]] || printf 'MINIO_ROOT_USER=magi-root\nMINIO_ROOT_PASSWORD=%s\n' "$(random)" > .env.s3-root
[[ -f .env.s3-app ]] || printf 'IAC_VERSION_S3_KEY=magi-app\nIAC_VERSION_S3_SECRET=%s\n' "$(random)" > .env.s3-app
docker=(docker)
docker info >/dev/null 2>&1 || docker=(sudo -n docker)
"${docker[@]}" compose --profile s3 up -d --wait s3
. ./.env.s3-app
{
  printf 'bucket=%q\nkey=%q\nsecret=%q\n' "$bucket" "$IAC_VERSION_S3_KEY" "$IAC_VERSION_S3_SECRET"
  cat <<'SCRIPT'
set -eu
export MC_CONFIG_DIR=/tmp/mc
mc alias set local http://127.0.0.1:9000 "$MINIO_ROOT_USER" "$MINIO_ROOT_PASSWORD" >/dev/null
mc mb --ignore-existing "local/$bucket" >/dev/null
mc anonymous set none "local/$bucket" >/dev/null
mc version enable "local/$bucket" >/dev/null
[ -n "$(mc ilm rule ls "local/$bucket" 2>/dev/null)" ] ||
  mc ilm rule add --noncurrent-expire-days 30 "local/$bucket" >/dev/null
cat > /tmp/policy.json <<JSON
{"Version": "2012-10-17", "Statement": [
  {"Effect": "Allow", "Action": ["s3:ListBucket"], "Resource": ["arn:aws:s3:::$bucket"]},
  {"Effect": "Allow", "Action": ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"], "Resource": ["arn:aws:s3:::$bucket/*"]}]}
JSON
mc admin policy create local magi-code /tmp/policy.json >/dev/null
mc admin user add local "$key" "$secret" >/dev/null
mc admin policy attach local magi-code --user "$key" >/dev/null 2>&1 || true
rm -rf /tmp/mc /tmp/policy.json
SCRIPT
} | "${docker[@]}" compose exec -T s3 sh
echo "Bucket $bucket is ready."
