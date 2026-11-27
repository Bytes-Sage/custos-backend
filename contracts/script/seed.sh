#!/usr/bin/env bash
# Resets the Custos demo (re-runnable, recycles tUSD8):
#   1. SeedDemo.s.sol  - fresh identities + fresh funded vault, writes the unsigned mandate
#   2. custos-pq sign  - owner signs the mandate with ML-DSA-65 (post-quantum)
#   3. custos-pq verify
#   4. SetMandate.s.sol - submits rules + PQ public key + signature on-chain
#
# Usage (from contracts/):  ./script/seed.sh [rpc]      rpc defaults to "aevum"
#   DEPLOY_NAME=fork ./script/seed.sh http://127.0.0.1:8545     # local dry run
set -euo pipefail
cd "$(dirname "$0")/.."

RPC="${1:-aevum}"
NAME="${DEPLOY_NAME:-aevum}"
export DEPLOY_NAME="$NAME"
set -a; source ../.env; set +a

PQ_DIR=../pq
PQ_BIN="$PQ_DIR/custos-pq"
PQ_KEY="${PQ_KEY:-$PQ_DIR/keys/owner.pq.json}"

export PKG_CONFIG_PATH="$HOME/.local/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}" CGO_ENABLED=1
(cd "$PQ_DIR" && go build -o custos-pq ./cmd/custos-pq)
if [ ! -f "$PQ_KEY" ]; then
  mkdir -p "$(dirname "$PQ_KEY")"
  "$PQ_BIN" keygen --out "$PQ_KEY"
fi

echo "== 1/4 seed identities + vault ($NAME via $RPC)"
forge script script/SeedDemo.s.sol --rpc-url "$RPC" --broadcast --slow -q

echo "== 2/4 PQ-sign mandate (ML-DSA-65)"
"$PQ_BIN" sign --key "$PQ_KEY" --mandate "deployments/$NAME.mandate.json" --out "deployments/$NAME.mandate.signed.json"

echo "== 3/4 verify signature"
"$PQ_BIN" verify --signed "deployments/$NAME.mandate.signed.json"

echo "== 4/4 set mandate on-chain"
forge script script/SetMandate.s.sol --rpc-url "$RPC" --broadcast -q

echo "done: deployments/$NAME.demo.json"
