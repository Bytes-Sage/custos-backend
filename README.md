# Custos (backend)

> **Your agent spends. Custos guards.**

Custos is a trust layer for AI agent payments on the **QDay Aevum testnet**. An owner puts tUSD8 in a vault, and an AI agent can spend it only inside rules the owner signed with a **post-quantum key (ML-DSA-65)**. Every payment goes through **escrow**. Every outcome becomes an on-chain **ERC-8004 review** of the seller, and sellers with a low score are cut off. The owner, or the owner's phone, can **freeze** everything at once.

This repo holds the smart contracts, the agent service, the demo sellers and the post-quantum signing tool.

| | |
|---|---|
| Live dashboard | **https://custos-web-gilt.vercel.app** |
| Agent API | https://54-74-132-80.sslip.io/health |
| Web dashboard repo | https://github.com/Bytes-Sage/custos-web |
| Mobile guardian app | https://github.com/Bytes-Sage/custos-mobile |
| Network | QDay Aevum testnet, chain `44005`, RPC `https://rpc-test.qday.info` |

---

## The problem

An AI agent that holds a wallet can be tricked. A prompt injection in a web page, a bad tool result or a seller that never delivers can drain it. Most agent wallets add a spending cap, and that's all. Custos adds four layers, all enforced by contracts:

1. **The agent can't overspend.** The vault checks a per-payment cap, a daily cap, an expiry, an optional seller allowlist and a minimum seller score on every `pay()`.
2. **The agent can't be cheated.** Money goes into escrow, not to the seller. No delivery means an automatic refund.
3. **Sellers earn real reputation.** Each settled escrow writes a review to an ERC-8004 reputation registry. Only the escrow contract can write, so reviews can't be faked.
4. **The rules are post-quantum signed.** The owner signs the mandate with ML-DSA-65 (QDay's `qday-pqc-sdk`). The vault stores its hash, and the agent verifies the signature before every payment.

And a human brake: **freeze**. The owner wallet, or a linked phone key that can *only* freeze, stops all payments in one transaction.

## How it works

```
 owner ──signs rules (ML-DSA-65)──► CustosVault ◄── freeze ── phone (guardian key)
                                       │  pay(seller, amount, reasonHash)
 agent ── 402 from seller ─────────────┤  checks: frozen? caps? expiry? allowlist? score ≥ min?
                                       ▼
                                  CustosEscrow ── markDelivered(receiptHash) ◄── seller
                                       │  confirm / reject (agent) · release / refund (keeper, anyone)
                                       ▼
                          CustosReputationAdapter ──► ERC-8004 ReputationRegistry
                                       │
                          score = (sum + 150) / (n + 3)   ← read back by the vault on the next pay()
```

**One payment, step by step**

1. The agent calls a seller API and gets **HTTP 402** with payment details (x402 style, scheme `custos-escrow`).
2. The agent re-reads the live mandate, checks its **ML-DSA-65 signature** and that it was signed by the owner's pinned key. If anything doesn't match, it refuses to pay.
3. The agent calls `vault.pay()`. The **contract** checks every rule. A hijacked agent hits a revert such as `OverPerPaymentCap` or `SellerReputationTooLow`, and the attempt is logged as blocked.
4. The money moves into `CustosEscrow`. The agent retries the request with `X-Custos-Escrow: <id>`.
5. The seller checks the escrow on-chain, returns the data and posts `keccak256(body)` as its delivery receipt.
6. The agent compares the hash with the body it received, then **confirms** (seller paid) or **rejects** (refunded).
7. If the seller never delivers, the **keeper** refunds after the delivery window. If the agent never answers, the keeper releases after the review window.
8. The escrow writes a review: **100** for delivered, **20** for rejected, **0** for not delivered. The seller's score updates on-chain.

## Contracts (Aevum testnet, 44005)

| Contract | Address | Role |
|---|---|---|
| CustosVault (demo) | [`0x8679…1321`](https://explorer-test.qday.info/address/0x8679A1e148de84ad08187CE4AF0FE063b6991321) | Holds tUSD8, enforces the mandate, freeze, guardian |
| CustosFactory | [`0x8243…2e2e`](https://explorer-test.qday.info/address/0x8243245F5d0d13949009C63a13b782946510e72e) | Creates new vaults |
| CustosEscrow | [`0x4b34…Aea8`](https://explorer-test.qday.info/address/0x4b3463FEe3a053b74eD92E93Fcf7b975DA4eAea8) | Delivery window 60 s, review window 120 s |
| CustosReputationAdapter | [`0x8e8E…998c`](https://explorer-test.qday.info/address/0x8e8E0f07c246507De19001e7b61aa338f51E998c) | The only writer of reviews; computes the score |
| IdentityRegistry (ERC-8004) | [`0x3827…2056`](https://explorer-test.qday.info/address/0x3827b64E2e96cDF27d7452141F3944d5C2272056) | Agent and seller identities |
| ReputationRegistry (ERC-8004) | [`0x9Fa1…Aa15`](https://explorer-test.qday.info/address/0x9Fa197e0663e1C66D0379e822EA767B5a3E9Aa15) | Reviews |
| tUSD8 | [`0x4565…3483`](https://explorer-test.qday.info/address/0x456569838f1d43009A91ebA4263147Afd7233483) | Test stablecoin, 6 decimals |

All six Custos contracts are **verified on the explorer** (source code visible), via [`contracts/script/verify-aevum.sh`](contracts/script/verify-aevum.sh).

Full list with the deploy block: [`contracts/deployments/aevum.json`](contracts/deployments/aevum.json). Demo actors (agent, sellers, owner): [`contracts/deployments/aevum.demo.json`](contracts/deployments/aevum.demo.json).

### Why some things are built this way

- **ERC-8004 isn't deployed on QDay yet**, so Custos deploys its own Identity and Reputation registries that follow the ERC-8004 interfaces. They can be swapped for the official ones later.
- **There's no ML-DSA precompile on the testnet yet**, so the contract can't check the PQ signature itself. The vault stores the mandate hash and `keccak256(pqPublicKey)` and emits the key and signature in `MandateSet`, so anyone can re-verify. The agent verifies before every payment. The vault has an `IPQVerifier` hook (`setPqVerifier`) ready for the precompile.
- **Safety doesn't depend on account abstraction.** Every limit is enforced inside `CustosVault`, not by a paymaster or session key.
- **The phone guardian can only freeze.** It can't unfreeze, withdraw, change rules or pay. Only the owner can unfreeze.

## Repo layout

| Folder | What | Stack |
|---|---|---|
| [`contracts/`](contracts) | Vault, factory, escrow, reputation adapter, ERC-8004 registries, deploy and seed scripts | Solidity, Foundry |
| [`agent/`](agent) | The agent service: mandate check, x402 payments, keeper, audit trail, REST + SSE API ([README](agent/README.md)) | NestJS, viem, SQLite |
| [`seller/`](seller) | Two demo sellers: `good-data` delivers real data, `bad-data` takes the money and hides a prompt injection ([README](seller/README.md)) | NestJS |
| [`pq/`](pq) | `custos-pq`: ML-DSA-65 keygen, sign and verify for mandates ([README](pq/README.md)) | Go, `qday-pqc-sdk`, liboqs |
| [`shared/`](shared) | ABIs, addresses, error texts and formatting shared by agent and sellers | TypeScript |

## Agent API

Reads are public. Actions that spend need `Authorization: Bearer $API_TOKEN` (the web dashboard adds it on the server).

| Method | Path | What |
|---|---|---|
| GET | `/health` | Agent, vault, chain, brain, key storage |
| GET | `/vault` | Balance, caps, remaining today, mandate status |
| GET | `/mandate` | Full PQ verification result |
| GET | `/sellers`, `/sellers/:address/score` | Sellers, services, prices, live reputation |
| GET | `/tasks`, `/tasks/:id`, `/activity`, `/escrows` | Tasks, audit trail, escrows |
| SSE | `/events` | Live activity stream |
| POST | `/tasks` `{prompt}` | Give the agent a job |
| POST | `/attack` | Demo: a hijacked agent tries to overspend (the vault blocks it) |
| POST | `/keeper/run` | Settle due escrows now |

## Run it

Needs Node 22+, pnpm, Foundry and (for signing) Go with liboqs 0.16. See [`pq/README.md`](pq/README.md).

```bash
pnpm install && pnpm build
cp .env.example .env                       # RPC, chain id, tUSD8, demo keys (test wallets only)
cp agent/.env.example agent/.env           # AGENT_KEYSTORE, TRUSTED_PQ_PUBKEY_HASH, API_TOKEN …
pnpm --filter @custos/agent keystore       # once: encrypt the agent key

pnpm sellers                               # good-data :4001, bad-data :4002
pnpm agent                                 # agent API :4000
```

Fresh demo vault on Aevum (identities, vault, PQ-signed mandate). **This sends real testnet transactions:**

```bash
cd contracts && ./script/seed.sh
```

No LLM key is needed. Without `ANTHROPIC_API_KEY` the agent uses a scripted planner. With one, it plans with Claude tool calling.

### Local copy of Aevum (no real tokens)

The web repo has a script that forks Aevum with anvil, deploys everything and plays a demo story:
`custos-web/scripts/dev-fork.sh --redeploy --story`.

## Tests

```bash
cd contracts && forge test        # vault, escrow, reputation, mandate hash, end-to-end, invariants
pnpm test                         # agent unit tests
pnpm test:e2e                     # agent end-to-end against a local fork
cd pq && go test ./...            # ML-DSA-65 sign/verify, tamper test, Go ⇄ Solidity hash match
```

## Security notes

- Test wallets and test tokens only. No mainnet keys anywhere.
- The agent key is stored in an **encrypted keystore**, never in plain text in production.
- The PQ private key stays with the owner. The agent only knows the hash of the owner's PQ public key and refuses mandates signed by any other key.
- Sellers can't write their own reviews: only the escrow, through the adapter, can.
- Blocked attempts that never reach the chain are labelled "Reported by agent" in the dashboard. Everything else is read from the chain.
