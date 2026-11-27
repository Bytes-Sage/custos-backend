# Custos agent service

An AI agent that buys pay-per-call data **only through a Custos vault**. NestJS + viem.

| Module | Job |
| --- | --- |
| `chain/` | viem clients for Aevum, addresses from `contracts/deployments/<name>.json`, agent key from an **encrypted v3 keystore**, serialised writes (no nonce races), retries |
| `mandate/` | Before **every** payment: re-reads the live mandate, finds its `MandateSet` event, runs `custos-pq verify` (ML-DSA-65), checks the key is the owner's pinned PQ key. Any mismatch → refuse to pay |
| `payments/` | x402-style flow: `402` → mandate check → `simulate pay()` → send → retry with `X-Custos-Escrow` → compare `keccak256(body)` with the seller's on-chain receipt → `confirm` or `reject`. Idempotent per (task, URL). Prompt-injection scanner for the audit trail |
| `keeper/` | Every 30 s: `refund` escrows past `deliverBy`, `release` escrows past the review window |
| `agent/` | The brain. Claude tool calling if `ANTHROPIC_API_KEY` is set, otherwise a free scripted planner. Tools: `list_sellers`, `get_seller_score`, `check_budget`, `buy`, `pay_seller` |
| `activity/` | SQLite audit trail of every attempt (paid, blocked, refunded, with reason + reasonHash) and a live SSE stream |
| `api/` | REST + SSE for the dashboard |

## Run

```bash
pnpm install && pnpm build                       # from the repo root
pnpm --filter @custos/agent keystore             # once: encrypt AGENT_PK into ~/.custos/agent.keystore.json
cp agent/.env.example agent/.env                 # set AGENT_KEYSTORE and TRUSTED_PQ_PUBKEY_HASH
pnpm sellers                                     # terminal 1: good-data :4001, bad-data :4002
pnpm agent                                       # terminal 2: agent API :4000 (asks for the keystore password)
curl -X POST localhost:4000/tasks -H 'Content-Type: application/json' \
  -d '{"prompt":"Plan a weekend in Paris: weather, EUR/USD rate, events and restaurant deals."}'
```

## API

| Method | Path | What |
| --- | --- | --- |
| GET | `/health` | agent address, vault, brain, key storage, demo mode |
| GET | `/vault` | balance, caps, remaining today, mandate status (amounts as `"1.00 tUSD8"`) |
| GET | `/mandate` | full PQ mandate verification result |
| GET | `/sellers` | sellers with services, prices and live reputation |
| GET | `/sellers/:address/score` | one seller's score and the vault minimum |
| POST | `/tasks` `{prompt}` | give the agent a job (runs in the background, one at a time) |
| GET | `/tasks`, `/tasks/:id` | task list / one task with its full activity |
| GET | `/activity?limit=` | audit trail, newest first |
| GET | `/escrows` | every escrow the agent opened and its state |
| SSE | `/events` | live activity stream (`activity` events + 15 s `ping`) |
| POST | `/attack` `{seller?, amount?}` | red-team: a hijacked agent tries to send 500 tUSD8 (bypasses the LLM) |
| POST | `/keeper/run` | run the keeper now |

If `API_TOKEN` is set, the POST routes need `Authorization: Bearer <token>`.

## Tests

```bash
pnpm test           # unit: keystore, error decoding, injection scanner
pnpm test:e2e       # full story on a local anvil fork of Aevum (no real tokens): 13 checks
```
