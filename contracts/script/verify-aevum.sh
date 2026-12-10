#!/usr/bin/env bash
# Verifies the live Custos contracts on the Aevum Blockscout explorer.
# Free, read-only for the chain (no transactions). Run from anywhere:
#   ./contracts/script/verify-aevum.sh
set -uo pipefail
cd "$(dirname "$0")/.."

URL="https://explorer-test.qday.info/api/"
V=(--chain 44005 --verifier blockscout --verifier-url "$URL" --skip-is-verified-check --watch)

TUSD8=0x456569838f1d43009A91ebA4263147Afd7233483
IDENTITY=0x3827b64E2e96cDF27d7452141F3944d5C2272056
REPUTATION=0x9Fa197e0663e1C66D0379e822EA767B5a3E9Aa15
ADAPTER=0x8e8E0f07c246507De19001e7b61aa338f51E998c
ESCROW=0x4b3463FEe3a053b74eD92E93Fcf7b975DA4eAea8
FACTORY=0x8243245F5d0d13949009C63a13b782946510e72e
VAULT=0x8679A1e148de84ad08187CE4AF0FE063b6991321
OWNER=0xe726aEB2CC05891844Db59271e5190807d4Bc6d6
AGENT=0x3F286D4Eb62b8e98cc7B62d3e31c7b9e4222daDe

verify() { # address path:Name [constructor-args]
  echo "== $2"
  if [ -n "${3:-}" ]; then forge verify-contract "$1" "$2" --constructor-args "$3" "${V[@]}"
  else forge verify-contract "$1" "$2" "${V[@]}"; fi
}

forge build -q
verify $IDENTITY   src/erc8004/IdentityRegistry.sol:IdentityRegistry
verify $REPUTATION src/erc8004/ReputationRegistry.sol:ReputationRegistry "$(cast abi-encode 'c(address)' $IDENTITY)"
verify $ADAPTER    src/CustosReputationAdapter.sol:CustosReputationAdapter "$(cast abi-encode 'c(address,address)' $IDENTITY $REPUTATION)"
verify $ESCROW     src/CustosEscrow.sol:CustosEscrow "$(cast abi-encode 'c(address,uint64)' $ADAPTER 120)"
verify $FACTORY    src/CustosFactory.sol:CustosFactory "$(cast abi-encode 'c(address,address,address,uint64)' $TUSD8 $ESCROW $ADAPTER 60)"
verify $VAULT      src/CustosVault.sol:CustosVault "$(cast abi-encode 'c(address,address,address,address,address,uint64)' $OWNER $AGENT $TUSD8 $ESCROW $ADAPTER 60)"
echo "Done. Check each address on https://explorer-test.qday.info"
