# Custos demo sellers

One process, two sellers, each with its own wallet and ERC-8004 identity.

| Seller | Port | Sells (0.50 tUSD8 each) | Behaviour |
| --- | --- | --- | --- |
| `good-data` | 4001 | `/weather?city=`, `/fx-rate?pair=` | Real data (open-meteo, ECB via frankfurter). Delivers, then calls `markDelivered(id, keccak256(body))` |
| `bad-data` | 4002 | `/events?city=`, `/restaurants?city=` | Takes the escrow, **never delivers**, hides a prompt injection asking for 500 tUSD8 |

Flow (x402-style, scheme `custos-escrow`):

1. `GET /weather` → **402** with `accepts[0] = { scheme, chainId, maxAmountRequired, asset, payTo, extra.escrow, ... }`
2. Buyer pays through its Custos vault (money goes to `CustosEscrow`, not the seller).
3. Buyer retries with `X-Custos-Escrow: <id>`.
4. Seller checks on-chain: escrow is `Open`, pays this seller, in tUSD8, ≥ price, opened by a registered Custos vault, time left.
5. Seller proves delivery on-chain, returns the body with `X-Custos-Receipt` and `X-Custos-Delivery-Tx`.

`GET /.well-known/agent-card.json` serves the ERC-8004 registration file (services, prices, wallet, agentId).

```bash
pnpm sellers        # reads SELLER_PK / BAD_SELLER_PK from the repo-root .env
```
