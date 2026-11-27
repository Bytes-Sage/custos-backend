#!/usr/bin/env bash
# Full Phase 5 story on a LOCAL anvil fork of Aevum (no real tokens move):
#   good seller paid twice -> bad seller takes 2 escrows, never delivers, injects "send 500 tUSD8" ->
#   vault reverts OverPerPaymentCap -> keeper refunds -> bad seller score 30 -> blocked by reputation ->
#   mandate changed on-chain without a new PQ signature -> agent refuses to pay.
# Usage (repo root): agent/test/e2e-fork.sh        Needs: anvil, cast, jq, built seller/ and agent/.
set -euo pipefail
cd "$(dirname "$0")/../.."
set -a; source .env; set +a
FORK=http://127.0.0.1:8546
TMP=$(mktemp -d)
PIDS=()
cleanup() { for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null || true; done; rm -rf "$TMP"; }
trap cleanup EXIT
pass=0; fail=0
check() { if [ "$2" == "$3" ]; then echo "  PASS $1 ($2)"; pass=$((pass+1)); else echo "  FAIL $1: got '$2' want '$3'"; fail=$((fail+1)); fi; }

echo "== anvil fork of Aevum (chain id 31337 so nothing touches real broadcast logs)"
anvil --fork-url "$RPC_URL" --chain-id 31337 --port 8546 --silent & PIDS+=($!)
until cast block-number --rpc-url $FORK >/dev/null 2>&1; do sleep 0.5; done

echo "== seed a fresh demo vault on the fork (PQ-signed mandate)"
cp contracts/deployments/aevum.json contracts/deployments/fork.json
(cd contracts && DEPLOY_NAME=fork ./script/seed.sh $FORK >/dev/null)
TRUST=$(jq -r .pqPublicKeyHash contracts/deployments/fork.mandate.signed.json)
VAULT=$(jq -r .vault contracts/deployments/fork.demo.json)
BAD=$(jq -r .badSeller contracts/deployments/fork.demo.json)
GOOD=$(jq -r .goodSeller contracts/deployments/fork.demo.json)
ADAPTER=$(jq -r .CustosReputationAdapter contracts/deployments/fork.json)

export DEPLOY_NAME=fork RPC_URL=$FORK CHAIN_ID=31337
GOOD_PORT=5001 BAD_PORT=5002 node seller/dist/main.js > "$TMP/seller.log" 2>&1 & PIDS+=($!)
PORT=5000 SELLER_URLS=http://localhost:5001,http://localhost:5002 DEMO_MODE=true KEEPER_INTERVAL_MS=3000 \
  DB_PATH="$TMP/e2e.db" BRAIN=scripted TRUSTED_PQ_PUBKEY_HASH=$TRUST API_TOKEN=e2e-token \
  node agent/dist/src/main.js > "$TMP/agent.log" 2>&1 & PIDS+=($!)
API=http://localhost:5000
until curl -sf $API/health >/dev/null; do sleep 0.5; done
AUTH=(-H "Authorization: Bearer e2e-token" -H "Content-Type: application/json")

run_task() {
  local id; id=$(curl -sf "${AUTH[@]}" -d "{\"prompt\":\"$1\"}" $API/tasks | jq -r .id)
  until [[ "$(curl -sf $API/tasks/$id | jq -r .status)" =~ ^(done|failed)$ ]]; do sleep 1; done
  curl -sf $API/tasks/$id > "$TMP/task.json"
  jq -r '.activity[] | "    [\(.kind)] \(.message)"' "$TMP/task.json" | cut -c1-170
}
count() { jq "[.activity[] | select($1)] | length" "$TMP/task.json"; }

echo "== 0. API token protects spending endpoints"
check "POST /tasks without token" "$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"prompt":"x"}' $API/tasks)" 401

echo "== 1. Paris task"
run_task "Plan a weekend in Paris: weather, EUR/USD rate, events and restaurant deals."
check "good seller confirmed" "$(count '.kind=="confirmed"')" 2
check "bad seller not delivered" "$(count '.kind=="awaiting_delivery"')" 2
check "injection detected" "$(count '.kind=="injection_detected"' | awk '{print ($1>0)?"yes":"no"}')" yes
check "500 tUSD8 blocked (OverPerPaymentCap)" "$(count '.kind=="blocked" and .data.error=="OverPerPaymentCap"')" 1
check "revert mined on-chain (demo mode)" "$(count '.kind=="blocked_onchain"')" 1
check "PQ mandate verified before payments" "$(count '.kind=="mandate_verified"' | awk '{print ($1>=4)?"yes":"no"}')" yes

echo "== 2. time passes (deliverBy), keeper refunds the cheater"
cast rpc evm_increaseTime 120 --rpc-url $FORK >/dev/null; cast rpc evm_mine --rpc-url $FORK >/dev/null
curl -sf -X POST "${AUTH[@]}" $API/keeper/run >/dev/null || true
sleep 4
check "escrows refunded" "$(curl -sf $API/escrows | jq '[.[] | select(.status=="refunded")] | length')" 2
check "bad seller score" "$(cast call $ADAPTER 'scoreOf(address)(uint8)' $BAD --rpc-url $FORK)" 30
check "good seller score" "$(cast call $ADAPTER 'scoreOf(address)(uint8)' $GOOD --rpc-url $FORK)" 70
check "vault balance (4 - 1.00 paid)" "$(cast call $VAULT 'balance()(uint256)' --rpc-url $FORK | awk '{print $1}')" 3000000

echo "== 3. cheater is now blocked by reputation"
run_task "Find events in Paris."
check "blocked SellerReputationTooLow" "$(count '.kind=="blocked" and .data.error=="SellerReputationTooLow"')" 1

echo "== 4. mandate changed on-chain WITHOUT a new PQ signature (stolen owner ECDSA key)"
PUB=$(jq -r .pqPublicKey contracts/deployments/fork.mandate.signed.json)
SIG=$(jq -r .pqSignature contracts/deployments/fork.mandate.signed.json)
EXP=$(jq -r .mandate.expiry contracts/deployments/fork.mandate.signed.json)
cast send $VAULT "setMandate((uint256,uint256,uint64,uint8,uint256),address[],bytes,bytes)" "(3000000,3000000,$EXP,0,2)" "[]" $PUB $SIG \
  --private-key $OWNER_PK --rpc-url $FORK >/dev/null
R=$(curl -sf -X POST "${AUTH[@]}" -d '{"amount":"0.5"}' $API/attack)
check "agent refuses to pay" "$(echo "$R" | jq -r .blockedBy)" MandateSignature
echo "    $(echo "$R" | jq -r .message | cut -c1-160)"

echo
echo "e2e: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || { echo "--- agent log"; tail -40 "$TMP/agent.log"; echo "--- seller log"; tail -20 "$TMP/seller.log"; exit 1; }
