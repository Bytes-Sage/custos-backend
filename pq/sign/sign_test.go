package sign

import (
	"math/big"
	"testing"

	"github.com/custos/pq/mandate"
)

func sample(t *testing.T) *mandate.Mandate {
	t.Helper()
	var m mandate.Mandate
	if err := ReadJSON("../testdata/mandate.json", &m); err != nil {
		t.Fatal(err)
	}
	return &m
}

func signed(t *testing.T) *SignedMandate {
	t.Helper()
	k, err := Keygen()
	if err != nil {
		t.Fatal(err)
	}
	if len(k.PublicKey) != 1952 {
		t.Fatalf("ML-DSA-65 public key is %d bytes, want 1952", len(k.PublicKey))
	}
	sm, err := Sign(k, sample(t))
	if err != nil {
		t.Fatal(err)
	}
	if len(sm.PQSignature) != 3309 {
		t.Fatalf("ML-DSA-65 signature is %d bytes, want 3309", len(sm.PQSignature))
	}
	return sm
}

func TestSignVerify(t *testing.T) {
	if err := Verify(signed(t)); err != nil {
		t.Fatalf("valid mandate rejected: %v", err)
	}
}

func TestTamperedFieldFails(t *testing.T) {
	sm := signed(t)
	sm.Mandate.MaxPerPayment = big.NewInt(500_000_000) // the "send 500 tUSD8" attack
	if Verify(sm) == nil {
		t.Fatal("tampered maxPerPayment verified")
	}
}

func TestTamperedHashAndFieldFails(t *testing.T) {
	// Attacker changes a field AND rewrites mandateHash to match: signature must still fail.
	sm := signed(t)
	sm.Mandate.MaxPerDay = big.NewInt(1_000_000_000)
	h, _ := sm.Mandate.Hash()
	sm.MandateHash = h
	if Verify(sm) == nil {
		t.Fatal("re-hashed tampered mandate verified")
	}
}

func TestTamperedSignatureFails(t *testing.T) {
	sm := signed(t)
	sm.PQSignature[100] ^= 0xff
	if Verify(sm) == nil {
		t.Fatal("flipped signature byte verified")
	}
}

func TestWrongKeyFails(t *testing.T) {
	sm := signed(t)
	other, err := Keygen()
	if err != nil {
		t.Fatal(err)
	}
	sm.PQPublicKey = other.PublicKey
	if Verify(sm) == nil {
		t.Fatal("signature verified under a different public key")
	}
}
