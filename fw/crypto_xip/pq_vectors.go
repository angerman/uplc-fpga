// Generate test-only signatures with the module versions in pq-devnet.
// Run via 'go run -mod=readonly /absolute/path/to/pq_vectors.go' there.
package main

import (
	"bytes"
	"fmt"

	"github.com/cloudflare/circl/sign/mldsa/mldsa44"
	"github.com/cloudflare/circl/sign/mldsa/mldsa65"
	"github.com/cloudflare/circl/sign/mldsa/mldsa87"
	"github.com/cloudflare/circl/sign/slhdsa"
	"github.com/pornin/go-fn-dsa/fndsa"
)

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func emit(id int, msg, pk, sig []byte, verify func([]byte) bool) {
	if !verify(sig) {
		panic("positive vector failed")
	}
	fmt.Printf("%d %x %x %x\n", id, msg, pk, sig)
	sig[85] ^= 1
	if verify(sig) {
		panic("tampered vector passed")
	}
}

func main() {
	msg := []byte("QuantumDingo")
	rng := bytes.NewReader(bytes.Repeat([]byte("test seed"), 1024))
	sp, ss, e := slhdsa.GenerateKey(rng, slhdsa.SHA2_128s)
	check(e)
	sm := slhdsa.NewMessage(msg)
	sig, e := slhdsa.SignDeterministic(&ss, sm, nil)
	check(e)
	pk, e := sp.MarshalBinary()
	check(e)
	emit(224, msg, pk, sig, func(s []byte) bool { return slhdsa.Verify(&sp, sm, s, nil) })

	fs, fp, e := fndsa.KeyGen(9, rng)
	check(e)
	sig, e = fndsa.Sign(rng, fs, nil, 0, msg)
	check(e)
	emit(225, msg, fp, sig, func(s []byte) bool { return fndsa.Verify(fp, nil, 0, msg, s) })

	seed := [32]byte{42}
	p4, s4 := mldsa44.NewKeyFromSeed(&seed)
	sig = make([]byte, mldsa44.SignatureSize)
	check(mldsa44.SignTo(s4, msg, nil, false, sig))
	emit(226, msg, p4.Bytes(), sig, func(s []byte) bool { return mldsa44.Verify(p4, msg, nil, s) })
	p6, s6 := mldsa65.NewKeyFromSeed(&seed)
	sig = make([]byte, mldsa65.SignatureSize)
	check(mldsa65.SignTo(s6, msg, nil, false, sig))
	emit(227, msg, p6.Bytes(), sig, func(s []byte) bool { return mldsa65.Verify(p6, msg, nil, s) })
	p8, s8 := mldsa87.NewKeyFromSeed(&seed)
	sig = make([]byte, mldsa87.SignatureSize)
	check(mldsa87.SignTo(s8, msg, nil, false, sig))
	emit(228, msg, p8.Bytes(), sig, func(s []byte) bool { return mldsa87.Verify(p8, msg, nil, s) })
}
