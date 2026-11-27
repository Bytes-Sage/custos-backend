# custos-pq

Post-quantum spending mandates for Custos. The owner signs the agent's spending rules with **ML-DSA-65** (FIPS 204) using QDay's [`qday-pqc-sdk`](https://github.com/qday-io/qday-pqc-sdk) (liboqs 0.16.0).

## What gets signed

The mandate is **ABI-encoded**, not JSON, so the vault contract can rebuild the exact same hash from its own stored rules:

```
mandateHash = keccak256(abi.encode(
  "CUSTOS_MANDATE_V1", uint256 chainId, address vault, address agent, address token,
  uint256 maxPerPayment, uint256 maxPerDay, uint64 expiry, uint8 minSellerScore,
  bytes32 sellersHash, uint256 nonce))

sellersHash = 0x0                                     (empty list = any seller above minSellerScore)
            = keccak256(abi.encode(address[] sorted))   (ascending, no duplicates)
```

The owner signs those 32 bytes. Public key = 1,952 bytes, signature = 3,309 bytes. Both are emitted on-chain in `MandateSet`; the vault stores only `mandateHash` and `keccak256(pqPublicKey)`.

Reference vector (`testdata/mandate.json`): `0x84de14c9a906753add9aaaf337c2d4fef8c120f41b79cee44e90eb2100f82b14`, cross-checked with Foundry `cast abi-encode` + `cast keccak`.

## Setup

```bash
./scripts/setup-liboqs.sh          # Linux: builds liboqs 0.16.0 into ~/.local (no sudo). macOS: Homebrew.
export PKG_CONFIG_PATH="$HOME/.local/lib/pkgconfig:$PKG_CONFIG_PATH" CGO_ENABLED=1
go build -o custos-pq ./cmd/custos-pq
go test ./...
```

## Usage

```bash
custos-pq keygen --out owner.pq.json                     # SECRET — never commit (gitignored)
custos-pq hash   --mandate mandate.json
custos-pq sign   --key owner.pq.json --mandate mandate.json --out mandate.signed.json
custos-pq verify --signed mandate.signed.json            # exit 0 = valid, 1 = invalid
custos-pq version                                        # linked liboqs version
```

`verify` never trusts the stored hash: it recomputes it from the mandate fields, checks `keccak256(pqPublicKey)`, then checks the ML-DSA-65 signature. Changing any rule, even with a re-computed hash, fails.

## Tests

- `mandate/`: known-hash vector, empty seller list, order independence, duplicate rejection, every field changes the hash, JSON round-trip.
- `sign/`: key/signature sizes, sign→verify, tampered field, tampered field + rewritten hash, flipped signature byte, wrong public key.

## On-chain verification

QDay's ML-DSA precompile is not on testnet yet, so the agent service verifies with this tool before every payment. The vault has an `IPQVerifier` hook (`address(0)` today) that will point at the precompile when it ships.
