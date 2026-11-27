// custos-pq: ML-DSA-65 keygen / hash / sign / verify for Custos spending mandates.
//
//	custos-pq keygen --out owner.pq.json
//	custos-pq hash   --mandate mandate.json
//	custos-pq sign   --key owner.pq.json --mandate mandate.json --out mandate.signed.json
//	custos-pq verify --signed mandate.signed.json      # exit 0 = valid, 1 = invalid
package main

import (
	"flag"
	"fmt"
	"os"

	"github.com/qday-io/qday-pqc-sdk/pqc"

	"github.com/custos/pq/mandate"
	"github.com/custos/pq/sign"
)

func usage() {
	fmt.Fprint(os.Stderr, `custos-pq — post-quantum (ML-DSA-65) mandates for Custos

usage:
  custos-pq keygen --out owner.pq.json
  custos-pq hash   --mandate mandate.json
  custos-pq sign   --key owner.pq.json --mandate mandate.json --out mandate.signed.json
  custos-pq verify --signed mandate.signed.json
  custos-pq version
`)
	os.Exit(2)
}

func die(format string, a ...any) {
	fmt.Fprintf(os.Stderr, "error: "+format+"\n", a...)
	os.Exit(1)
}

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	fs := flag.NewFlagSet(os.Args[1], flag.ExitOnError)
	out := fs.String("out", "", "output file")
	keyPath := fs.String("key", "", "key file from keygen")
	mandatePath := fs.String("mandate", "", "mandate JSON")
	signedPath := fs.String("signed", "", "signed mandate JSON")
	_ = fs.Parse(os.Args[2:])

	switch os.Args[1] {
	case "keygen":
		if *out == "" {
			die("--out is required")
		}
		if _, err := os.Stat(*out); err == nil {
			die("%s already exists; refusing to overwrite a key", *out)
		}
		k, err := sign.Keygen()
		if err != nil {
			die("%v", err)
		}
		if err := sign.WriteJSON(*out, k, 0o600); err != nil {
			die("%v", err)
		}
		fmt.Printf("wrote %s (ML-DSA-65, public key %d bytes)\nKEEP THIS FILE SECRET. Never commit it.\n", *out, len(k.PublicKey))

	case "hash":
		if *mandatePath == "" {
			die("--mandate is required")
		}
		var m mandate.Mandate
		if err := sign.ReadJSON(*mandatePath, &m); err != nil {
			die("%v", err)
		}
		h, err := m.Hash()
		if err != nil {
			die("%v", err)
		}
		fmt.Println(h.Hex())

	case "sign":
		if *keyPath == "" || *mandatePath == "" || *out == "" {
			die("--key, --mandate and --out are required")
		}
		var k sign.KeyFile
		if err := sign.ReadJSON(*keyPath, &k); err != nil {
			die("%v", err)
		}
		var m mandate.Mandate
		if err := sign.ReadJSON(*mandatePath, &m); err != nil {
			die("%v", err)
		}
		sm, err := sign.Sign(&k, &m)
		if err != nil {
			die("%v", err)
		}
		if err := sign.WriteJSON(*out, sm, 0o644); err != nil {
			die("%v", err)
		}
		fmt.Printf("mandateHash %s\nwrote %s\n", sm.MandateHash.Hex(), *out)

	case "verify":
		if *signedPath == "" {
			die("--signed is required")
		}
		var sm sign.SignedMandate
		if err := sign.ReadJSON(*signedPath, &sm); err != nil {
			die("%v", err)
		}
		if err := sign.Verify(&sm); err != nil {
			fmt.Fprintf(os.Stderr, "INVALID: %v\n", err)
			os.Exit(1)
		}
		fmt.Printf("VALID ML-DSA-65 mandate %s\n", sm.MandateHash.Hex())

	case "version":
		fmt.Printf("liboqs %s\n", pqc.Version())

	default:
		usage()
	}
}
