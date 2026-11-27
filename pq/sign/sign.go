// Package sign wraps QDay's qday-pqc-sdk (liboqs ML-DSA-65) for Custos mandates.
package sign

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"

	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/common/hexutil"
	"github.com/ethereum/go-ethereum/crypto"
	"github.com/qday-io/qday-pqc-sdk/pqc"

	"github.com/custos/pq/mandate"
)

// Algorithm is the only algorithm Custos accepts.
const Algorithm = pqc.AlgMLDSA65

// KeyFile is the on-disk ML-DSA-65 key pair. It holds the SECRET key: never commit it.
type KeyFile struct {
	Algorithm string        `json:"algorithm"`
	PublicKey hexutil.Bytes `json:"publicKey"`
	SecretKey hexutil.Bytes `json:"secretKey"`
}

// SignedMandate is what the owner publishes and what the contract's MandateSet event mirrors.
type SignedMandate struct {
	Mandate       mandate.Mandate `json:"mandate"`
	MandateHash   common.Hash     `json:"mandateHash"`
	PQPublicKey   hexutil.Bytes   `json:"pqPublicKey"`
	PQPubKeyHash  common.Hash     `json:"pqPublicKeyHash"` // keccak256(pqPublicKey), stored on-chain
	PQSignature   hexutil.Bytes   `json:"pqSignature"`
	SignAlgorithm string          `json:"algorithm"`
}

// Keygen creates a fresh ML-DSA-65 key pair.
func Keygen() (*KeyFile, error) {
	s, err := pqc.Generate(Algorithm)
	if err != nil {
		return nil, err
	}
	defer s.Clean()
	return &KeyFile{
		Algorithm: s.Algorithm(),
		PublicKey: append([]byte(nil), s.PublicKey()...),
		SecretKey: append([]byte(nil), s.SecretKey()...),
	}, nil
}

// Sign hashes the mandate and signs the 32-byte hash with ML-DSA-65.
func Sign(k *KeyFile, m *mandate.Mandate) (*SignedMandate, error) {
	if k.Algorithm != Algorithm {
		return nil, fmt.Errorf("key algorithm %q, want %q", k.Algorithm, Algorithm)
	}
	h, err := m.Hash()
	if err != nil {
		return nil, err
	}
	s, err := pqc.New(Algorithm, k.SecretKey, k.PublicKey)
	if err != nil {
		return nil, err
	}
	defer s.Clean()
	sig, err := s.Sign(h.Bytes())
	if err != nil {
		return nil, err
	}
	return &SignedMandate{
		Mandate: *m, MandateHash: h,
		PQPublicKey: k.PublicKey, PQPubKeyHash: crypto.Keccak256Hash(k.PublicKey),
		PQSignature: sig, SignAlgorithm: Algorithm,
	}, nil
}

// Verify recomputes the hash from the mandate fields and checks every claim in the file.
// It never trusts the stored mandateHash: a tampered field always fails.
func Verify(sm *SignedMandate) error {
	if sm.SignAlgorithm != Algorithm {
		return fmt.Errorf("algorithm %q, want %q", sm.SignAlgorithm, Algorithm)
	}
	h, err := sm.Mandate.Hash()
	if err != nil {
		return err
	}
	if h != sm.MandateHash {
		return fmt.Errorf("mandate fields hash to %s, file claims %s", h.Hex(), sm.MandateHash.Hex())
	}
	if crypto.Keccak256Hash(sm.PQPublicKey) != sm.PQPubKeyHash {
		return errors.New("pqPublicKeyHash does not match pqPublicKey")
	}
	ok, err := pqc.Verify(Algorithm, h.Bytes(), sm.PQSignature, sm.PQPublicKey)
	if err != nil {
		return err
	}
	if !ok {
		return errors.New("ML-DSA-65 signature is invalid")
	}
	return nil
}

// ReadJSON / WriteJSON are small helpers for the CLI.
func ReadJSON(path string, v any) error {
	b, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return json.Unmarshal(b, v)
}

func WriteJSON(path string, v any, perm os.FileMode) error {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, append(b, '\n'), perm)
}
