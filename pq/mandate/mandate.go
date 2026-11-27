// Package mandate defines the Custos spending mandate and its canonical hash.
//
// The hash MUST match contracts/src/libraries/MandateLib.sol byte for byte:
//
//	mandateHash = keccak256(abi.encode(
//	    "CUSTOS_MANDATE_V1", chainId, vault, agent, token,
//	    maxPerPayment, maxPerDay, uint64 expiry, uint8 minSellerScore,
//	    sellersHash, nonce))
//
//	sellersHash = 0x0                                   if sellers is empty (any seller)
//	            = keccak256(abi.encode(address[] sorted)) otherwise (strictly ascending, no duplicates)
package mandate

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"sort"

	"github.com/ethereum/go-ethereum/accounts/abi"
	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/crypto"
)

// DomainTag separates Custos mandate hashes from any other signed data.
const DomainTag = "CUSTOS_MANDATE_V1"

// Mandate is the set of spending rules the owner signs.
type Mandate struct {
	ChainID        *big.Int
	Vault          common.Address
	Agent          common.Address
	Token          common.Address
	MaxPerPayment  *big.Int // token base units (tUSD8 = 6 decimals)
	MaxPerDay      *big.Int
	Expiry         uint64 // unix seconds
	MinSellerScore uint8  // 0-100
	Sellers        []common.Address
	Nonce          *big.Int
}

var (
	tString, _   = abi.NewType("string", "", nil)
	tUint256, _  = abi.NewType("uint256", "", nil)
	tUint64, _   = abi.NewType("uint64", "", nil)
	tUint8, _    = abi.NewType("uint8", "", nil)
	tAddress, _  = abi.NewType("address", "", nil)
	tBytes32, _  = abi.NewType("bytes32", "", nil)
	tAddrList, _ = abi.NewType("address[]", "", nil)

	mandateArgs = abi.Arguments{
		{Type: tString}, {Type: tUint256}, {Type: tAddress}, {Type: tAddress}, {Type: tAddress},
		{Type: tUint256}, {Type: tUint256}, {Type: tUint64}, {Type: tUint8}, {Type: tBytes32}, {Type: tUint256},
	}
	sellersArgs = abi.Arguments{{Type: tAddrList}}
)

// SortSellers returns a copy of the sellers sorted ascending by address bytes.
func SortSellers(sellers []common.Address) []common.Address {
	out := append([]common.Address(nil), sellers...)
	sort.Slice(out, func(i, j int) bool { return bytes.Compare(out[i][:], out[j][:]) < 0 })
	return out
}

// SellersHash returns 0x0 for an empty list, else keccak256(abi.encode(sortedSellers)).
func SellersHash(sellers []common.Address) (common.Hash, error) {
	if len(sellers) == 0 {
		return common.Hash{}, nil
	}
	sorted := SortSellers(sellers)
	for i := 1; i < len(sorted); i++ {
		if sorted[i] == sorted[i-1] {
			return common.Hash{}, fmt.Errorf("duplicate seller %s", sorted[i].Hex())
		}
	}
	enc, err := sellersArgs.Pack(sorted)
	if err != nil {
		return common.Hash{}, err
	}
	return crypto.Keccak256Hash(enc), nil
}

// Validate checks the fields are well-formed.
func (m *Mandate) Validate() error {
	switch {
	case m.ChainID == nil || m.ChainID.Sign() <= 0:
		return errors.New("chainId must be > 0")
	case m.MaxPerPayment == nil || m.MaxPerPayment.Sign() < 0:
		return errors.New("maxPerPayment must be >= 0")
	case m.MaxPerDay == nil || m.MaxPerDay.Sign() < 0:
		return errors.New("maxPerDay must be >= 0")
	case m.MaxPerPayment.Cmp(m.MaxPerDay) > 0:
		return errors.New("maxPerPayment must be <= maxPerDay")
	case m.MinSellerScore > 100:
		return errors.New("minSellerScore must be 0-100")
	case m.Nonce == nil || m.Nonce.Sign() < 0:
		return errors.New("nonce must be >= 0")
	}
	return nil
}

// Encode returns abi.encode(...) of the mandate — the exact preimage of the hash.
func (m *Mandate) Encode() ([]byte, error) {
	if err := m.Validate(); err != nil {
		return nil, err
	}
	sh, err := SellersHash(m.Sellers)
	if err != nil {
		return nil, err
	}
	return mandateArgs.Pack(DomainTag, m.ChainID, m.Vault, m.Agent, m.Token,
		m.MaxPerPayment, m.MaxPerDay, m.Expiry, m.MinSellerScore, [32]byte(sh), m.Nonce)
}

// Hash returns keccak256(Encode()). This 32-byte value is what the owner signs.
func (m *Mandate) Hash() (common.Hash, error) {
	enc, err := m.Encode()
	if err != nil {
		return common.Hash{}, err
	}
	return crypto.Keccak256Hash(enc), nil
}

// jsonMandate is the on-disk form. Big numbers are decimal strings so nothing loses precision.
type jsonMandate struct {
	ChainID        string           `json:"chainId"`
	Vault          common.Address   `json:"vault"`
	Agent          common.Address   `json:"agent"`
	Token          common.Address   `json:"token"`
	MaxPerPayment  string           `json:"maxPerPayment"`
	MaxPerDay      string           `json:"maxPerDay"`
	Expiry         uint64           `json:"expiry"`
	MinSellerScore uint8            `json:"minSellerScore"`
	Sellers        []common.Address `json:"sellers"`
	Nonce          string           `json:"nonce"`
}

func parseBig(name, s string) (*big.Int, error) {
	v, ok := new(big.Int).SetString(s, 10)
	if !ok {
		return nil, fmt.Errorf("%s: invalid decimal integer %q", name, s)
	}
	return v, nil
}

func (m Mandate) MarshalJSON() ([]byte, error) {
	str := func(b *big.Int) string {
		if b == nil {
			return "0"
		}
		return b.String()
	}
	sellers := m.Sellers
	if sellers == nil {
		sellers = []common.Address{}
	}
	return json.Marshal(jsonMandate{
		ChainID: str(m.ChainID), Vault: m.Vault, Agent: m.Agent, Token: m.Token,
		MaxPerPayment: str(m.MaxPerPayment), MaxPerDay: str(m.MaxPerDay),
		Expiry: m.Expiry, MinSellerScore: m.MinSellerScore, Sellers: sellers, Nonce: str(m.Nonce),
	})
}

func (m *Mandate) UnmarshalJSON(data []byte) error {
	var j jsonMandate
	dec := json.NewDecoder(bytes.NewReader(data))
	if err := dec.Decode(&j); err != nil {
		return err
	}
	var err error
	if m.ChainID, err = parseBig("chainId", j.ChainID); err != nil {
		return err
	}
	if m.MaxPerPayment, err = parseBig("maxPerPayment", j.MaxPerPayment); err != nil {
		return err
	}
	if m.MaxPerDay, err = parseBig("maxPerDay", j.MaxPerDay); err != nil {
		return err
	}
	if m.Nonce, err = parseBig("nonce", j.Nonce); err != nil {
		return err
	}
	m.Vault, m.Agent, m.Token = j.Vault, j.Agent, j.Token
	m.Expiry, m.MinSellerScore, m.Sellers = j.Expiry, j.MinSellerScore, j.Sellers
	return nil
}
