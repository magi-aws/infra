#!/usr/bin/env bash
# Build the containers from reviewed commits and push them to ECR. BUILD_ONLY=1 stops before the push.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/images/versions.env"
release="${APP_SHA:0:7}-${ENGINE_SHA:0:7}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

fetch() {
  git init -q "$1"
  git -C "$1" fetch -q --depth 1 "https://github.com/magi-aws/$1.git" "$2"
  git -C "$1" checkout -q FETCH_HEAD
}
fetch app "$APP_SHA"
fetch multi-agent-system "$ENGINE_SHA"
curl -fsS https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem -o rds.pem
grep -q 'BEGIN CERTIFICATE' rds.pem
cp "$root/images/setup_database.py" .

export DOCKER_BUILDKIT=1
docker build -q -f app/frontend/Dockerfile --build-arg NGINX_CONFIG=fargate.conf -t "frontend:$release" app
docker build -q -f app/backend/Dockerfile --target local -t backend-base:ci app
docker build -q --target local -t engine-base:ci multi-agent-system
for name in backend engine setup; do
  docker build -q -f "$root/images/Dockerfile" --build-arg BACKEND=backend-base:ci --build-arg ENGINE=engine-base:ci \
    --target "$name" -t "$name:$release" .
done
if [[ -n ${BUILD_ONLY:-} ]]; then exit; fi

account=$(cut -d: -f5 <<< "$BUILDER_ARN")
registry="$account.dkr.ecr.$AWS_REGION.amazonaws.com"
aws ecr get-login-password | docker login --username AWS --password-stdin "$registry" >/dev/null
echo '## Images' >> "$GITHUB_STEP_SUMMARY"
for name in frontend backend engine setup; do
  repository="iac-generator-prod/$name"
  # Tags never change, so a release that is already there is left alone.
  if ! aws ecr describe-images --repository-name "$repository" --image-ids "imageTag=$release" >/dev/null 2>&1; then
    docker tag "$name:$release" "$registry/$repository:$release"
    docker push -q "$registry/$repository:$release"
  fi
  echo "- \`$repository:$release\`" >> "$GITHUB_STEP_SUMMARY"
done
