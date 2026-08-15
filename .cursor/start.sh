#!/usr/bin/env bash
# Per-boot reconciliation for Lokumu AI: bring up PostgreSQL and Ollama.
# Must be idempotent and return promptly; the API/web dev servers run as
# environment terminals.
set -euo pipefail

echo "==> Starting PostgreSQL"
sudo pg_ctlcluster 16 main start 2>/dev/null || true
for _ in $(seq 1 30); do
  if sudo -u postgres pg_isready -q; then break; fi
  sleep 1
done

echo "==> Starting Ollama"
if ! curl -sf http://localhost:11434/api/tags >/dev/null 2>&1; then
  nohup ollama serve >/tmp/ollama.log 2>&1 &
  for _ in $(seq 1 30); do
    if curl -sf http://localhost:11434/api/tags >/dev/null 2>&1; then break; fi
    sleep 1
  done
fi

echo "==> Services ready (PostgreSQL + Ollama)"
