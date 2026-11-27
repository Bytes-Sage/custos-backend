package mandate

import (
	"encoding/json"
	"math/big"
	"os"
	"testing"

	"github.com/ethereum/go-ethereum/common"
)

// Reference values computed independently with Foundry's `cast abi-encode` + `cast keccak`
// (Solidity ABI semantics). Phase 2's MandateHash.t.sol must produce the same values.
const (
	wantSellersHash = "0x83a0f6d7490f85430c4e11af16f145afe84a0e6e88d73644829be2f6192559f2"
	wantHash        = "0x84de14c9a906753add9aaaf337c2d4fef8c120f41b79cee44e90eb2100f82b14"
	wantHashNoList  = "0xc6f3f48cb0969e1900f953628297b128fa974bba72991693574d387e1866eb79"
)

func load(t *testing.T) *Mandate {
	t.Helper()
	b, err := os.ReadFile("../testdata/mandate.json")
	if err != nil {
		t.Fatal(err)
	}
	var m Mandate
	if err := json.Unmarshal(b, &m); err != nil {
		t.Fatal(err)
	}
	return &m
}

func TestKnownHash(t *testing.T) {
	m := load(t)
	sh, err := SellersHash(m.Sellers)
	if err != nil {
		t.Fatal(err)
	}
	if sh.Hex() != wantSellersHash {
		t.Fatalf("sellersHash = %s, want %s", sh.Hex(), wantSellersHash)
	}
	h, err := m.Hash()
	if err != nil {
		t.Fatal(err)
	}
	if h.Hex() != wantHash {
		t.Fatalf("hash = %s, want %s", h.Hex(), wantHash)
	}
}

func TestEmptySellersMeansZeroHash(t *testing.T) {
	m := load(t)
	m.Sellers = nil
	h, err := m.Hash()
	if err != nil {
		t.Fatal(err)
	}
	if h.Hex() != wantHashNoList {
		t.Fatalf("hash = %s, want %s", h.Hex(), wantHashNoList)
	}
}

func TestSellerOrderDoesNotMatter(t *testing.T) {
	m := load(t)
	h1, _ := m.Hash()
	m.Sellers[0], m.Sellers[1] = m.Sellers[1], m.Sellers[0]
	h2, _ := m.Hash()
	if h1 != h2 {
		t.Fatal("hash depends on seller order")
	}
}

func TestDuplicateSellerRejected(t *testing.T) {
	m := load(t)
	m.Sellers = append(m.Sellers, m.Sellers[0])
	if _, err := m.Hash(); err == nil {
		t.Fatal("expected duplicate seller error")
	}
}

// Tamper test: changing any single field must change the hash.
func TestTamperChangesHash(t *testing.T) {
	base := load(t)
	want, _ := base.Hash()
	tamper := map[string]func(m *Mandate){
		"chainId":        func(m *Mandate) { m.ChainID = big.NewInt(1) },
		"vault":          func(m *Mandate) { m.Vault[19] ^= 1 },
		"agent":          func(m *Mandate) { m.Agent[19] ^= 1 },
		"token":          func(m *Mandate) { m.Token[19] ^= 1 },
		"maxPerPayment":  func(m *Mandate) { m.MaxPerPayment = big.NewInt(2000001) },
		"maxPerDay":      func(m *Mandate) { m.MaxPerDay = big.NewInt(10000001) },
		"expiry":         func(m *Mandate) { m.Expiry++ },
		"minSellerScore": func(m *Mandate) { m.MinSellerScore = 39 },
		"sellers":        func(m *Mandate) { m.Sellers = m.Sellers[:1] },
		"nonce":          func(m *Mandate) { m.Nonce = big.NewInt(2) },
	}
	for name, f := range tamper {
		m := load(t)
		f(m)
		got, err := m.Hash()
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if got == want {
			t.Errorf("tampering %s did not change the hash", name)
		}
	}
}

func TestValidate(t *testing.T) {
	m := load(t)
	m.MinSellerScore = 101
	if m.Validate() == nil {
		t.Error("score > 100 accepted")
	}
	m = load(t)
	m.MaxPerPayment = big.NewInt(20_000_000)
	if m.Validate() == nil {
		t.Error("perPayment > perDay accepted")
	}
}

func TestJSONRoundTrip(t *testing.T) {
	m := load(t)
	b, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	var back Mandate
	if err := json.Unmarshal(b, &back); err != nil {
		t.Fatal(err)
	}
	h1, _ := m.Hash()
	h2, _ := back.Hash()
	if h1 != h2 {
		t.Fatal("hash changed after JSON round trip")
	}
	_ = common.Address{}
}
