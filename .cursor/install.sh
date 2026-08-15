#!/usr/bin/env bash
# Idempotent Cloud Agent install for Lokumu AI.
# Installs system + app dependencies, provisions PostgreSQL (+pgvector) and a
# small local Ollama model, then migrates and seeds the RAG corpus.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export DEBIAN_FRONTEND=noninteractive

echo "==> Installing system packages (PostgreSQL 16 + pgvector, zstd, curl)"
sudo apt-get update -qq
sudo apt-get install -y -qq \
  postgresql postgresql-contrib postgresql-16-pgvector \
  zstd curl ca-certificates

echo "==> Installing Ollama (skipped if already present)"
if ! command -v ollama >/dev/null 2>&1; then
  curl -fsSL https://ollama.com/install.sh | sh
fi

echo "==> Starting PostgreSQL"
sudo pg_ctlcluster 16 main start 2>/dev/null || true
for _ in $(seq 1 30); do
  if sudo -u postgres pg_isready -q; then break; fi
  sleep 1
done

echo "==> Provisioning database role + database + pgvector extension"
sudo -u postgres psql -c "ALTER USER postgres WITH PASSWORD 'password';"
sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='lokumu'" | grep -q 1 \
  || sudo -u postgres createdb lokumu
sudo -u postgres psql -d lokumu -c "CREATE EXTENSION IF NOT EXISTS vector;"

echo "==> Writing local .env files (only if missing)"
if [ ! -f lokumu-api/.env ]; then
  cat > lokumu-api/.env <<'ENV'
DATABASE_URL="postgresql://postgres:password@localhost:5432/lokumu?schema=public"
JWT_SECRET="lokumu-dev-secret-change-in-production"
LLM_PROVIDER=ollama
HF_TOKEN=
HF_MODEL_ID=Qwen/Qwen2.5-7B-Instruct
HF_INFERENCE_URL=https://router.huggingface.co
HF_ENDPOINT_URL=
HF_TIMEOUT_MS=120000
HF_FALLBACK_TO_OLLAMA=false
HF_AUTOTRAIN_ALLOW_PAID=false
HF_USERNAME=
HF_DATASET_ID=
HF_AUTOTRAIN_BASE_MODEL=Qwen/Qwen2.5-7B-Instruct
HF_AUTOTRAIN_PROJECT=lokumu-kit-lin-qwen
HF_AUTOTRAIN_BACKEND=spaces-t4-small
HF_AUTOTRAIN_EPOCHS=2
HF_AUTOTRAIN_MIN_DIALOGUES=5
OLLAMA_BASE_URL="http://localhost:11434"
PORT=7001
OLLAMA_MODEL=qwen2.5:0.5b
OLLAMA_FALLBACK_MODEL=qwen2.5:0.5b
OLLAMA_TIMEOUT_MS=120000
CONVERSATION_HISTORY_TURNS=10
RAG_TOP_K_VAGUE=8
RAG_TOP_K_PRECISE=3
TRAINING_AUTO_APPROVE=true
DEMO_USER_ID=
EMBEDDING_FALLBACK_MOCK="true"
COMMUNITY_AUTO_APPROVE="true"
REDIS_URL="redis://localhost:6379"
ENV
fi
if [ ! -f lokumu-web/.env ]; then
  cat > lokumu-web/.env <<'ENV'
NEXT_PUBLIC_API_URL=http://localhost:7001
NEXT_PUBLIC_WS_URL=http://localhost:7001
GOOGLE_CLIENT_ID=your-google-client-id
GOOGLE_CLIENT_SECRET=your-google-client-secret
NEXTAUTH_SECRET=lokumu-dev-nextauth-secret
NEXTAUTH_URL=http://localhost:7000
ENV
fi

echo "==> Starting Ollama and pulling the demo model"
if ! curl -sf http://localhost:11434/api/tags >/dev/null 2>&1; then
  nohup ollama serve >/tmp/ollama-install.log 2>&1 &
  for _ in $(seq 1 30); do
    if curl -sf http://localhost:11434/api/tags >/dev/null 2>&1; then break; fi
    sleep 1
  done
fi
ollama pull qwen2.5:0.5b

echo "==> Installing API dependencies + Prisma client"
cd "$ROOT_DIR/lokumu-api"
npm install
npx prisma generate
npx prisma migrate deploy

echo "==> Enabling pgvector column and seeding corpus (seed only when empty)"
npm run db:pgvector
CHUNKS="$(PGPASSWORD=password psql -h 127.0.0.1 -U postgres -d lokumu -tAc 'SELECT count(*) FROM "Chunk"' 2>/dev/null || echo 0)"
if [ "${CHUNKS:-0}" = "0" ]; then
  npm run seed
fi
npm run db:backfill-vectors

echo "==> Installing web dependencies"
cd "$ROOT_DIR/lokumu-web"
npm ci

echo "==> Install complete"
