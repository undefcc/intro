#!/usr/bin/env bash
# Build web-intro locally, push the image to ACR, then roll it out on the ECS.
# Replaces the old Jenkins job: Jenkins only did "docker pull + run" on the ECS,
# while the image itself was built in GitHub Actions / locally.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

NODE_BIN="${NODE_BIN:-$HOME/.nvm/versions/node/v20.19.5/bin}"
export PATH="$NODE_BIN:$PATH"

SSH_KEY_FILE="${SSH_KEY:-$HOME/Downloads/secret/caelus2.pem}"
TARGET="${INTRO_HOST:-root@47.115.57.172}"
CRED_DIR="${CRED_DIR:-$(dirname "$PROJECT_DIR")/credentials}"

if [ -z "${ACR_PASSWORD:-}" ] && [ -f "$CRED_DIR/intro.env" ]; then
  set -a; . "$CRED_DIR/intro.env"; set +a
fi
: "${ACR_REGISTRY:?missing ACR_REGISTRY}"
: "${ACR_NAMESPACE:?missing ACR_NAMESPACE}"
: "${ACR_USERNAME:?missing ACR_USERNAME}"
: "${ACR_PASSWORD:?missing ACR_PASSWORD}"
: "${AI_302_API_KEY:?missing AI_302_API_KEY}"

SHA="$(git -C "$PROJECT_DIR" rev-parse --short HEAD)"
IMAGE="$ACR_REGISTRY/$ACR_NAMESPACE/web-intro:$SHA"
LATEST="$ACR_REGISTRY/$ACR_NAMESPACE/web-intro:latest"
APP_NAME="web-intro"

echo "== build $SHA ($(node -v))"
npm ci --silent
npm run build

echo "== docker context"
rm -rf docker-build-context
mkdir -p docker-build-context
shopt -s dotglob
cp -r .next/standalone/* docker-build-context/
shopt -u dotglob
cp server.js docker-build-context/

echo "== docker build (linux/amd64) + push"
printf '%s' "$ACR_PASSWORD" | docker login --username "$ACR_USERNAME" --password-stdin "$ACR_REGISTRY"
docker buildx build --platform linux/amd64 --push \
  -t "$IMAGE" -t "$LATEST" -f script/Dockerfile docker-build-context

echo "== deploy on ECS"
ssh -i "$SSH_KEY_FILE" -o StrictHostKeyChecking=accept-new "$TARGET" "bash -s" <<REMOTE
set -e
printf '%s' '$ACR_PASSWORD' | docker login --username '$ACR_USERNAME' --password-stdin '$ACR_REGISTRY'
docker pull '$IMAGE'
docker stop $APP_NAME || true
docker rm $APP_NAME || true
docker run -d -p 3000:3000 -p 3001:3001 \\
  --name $APP_NAME \\
  -e NODE_ENV=production \\
  -e AI_302_API_KEY='$AI_302_API_KEY' \\
  --restart unless-stopped \\
  '$IMAGE'
docker network connect compose_default $APP_NAME || true
docker inspect --format '{{.Name}} {{.State.Status}}' $APP_NAME
REMOTE
echo "== done: $IMAGE"
