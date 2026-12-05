package main

import (
	"fmt"
	"math/rand/v2"
)

func main() {
	for _, seed := range []uint64{1, 42, 0xdeadbeef, 18446744073709551615} {
		r := rand.New(rand.NewPCG(seed, seed^0x9e3779b97f4a7c15))
		for i := 0; i < 40; i++ {
			switch i % 5 {
			case 0:
				fmt.Printf("%d u64 %d\n", seed, r.Uint64())
			case 1:
				n := uint64(i*7919 + 3)
				fmt.Printf("%d u64n %d %d\n", seed, n, r.Uint64N(n))
			case 2:
				n := []int{1, 2, 100, 99000, 7, 1 << 20, 3}[i%7]
				fmt.Printf("%d intn %d %d\n", seed, n, r.IntN(n))
			case 3:
				fmt.Printf("%d f64 %.17g\n", seed, r.Float64())
			case 4:
				n := int64(1)<<62 + int64(i)
				fmt.Printf("%d i64n %d %d\n", seed, n, r.Int64N(n))
			}
		}
	}
}
