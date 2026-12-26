# 16 little-endian 32-bit limbs, streamed low half first, plus one
# sign/overflow half-word. A=5632, B=5698, accumulator/remainder=5764.
# Carry survives memory operations, loop tests and address increments.
expand: ld t p; cmpi t 0; ne typeError; lz j p; addi p 12
set i 66; sub i j; call copy; addi p -1; lb t p; shr t 7; set u 0; sub u t
extend: sb u q; addi q 1; addi i -1; cmpi i 0; ne extend; ret

finishInt: mov p v; lit q 5632; call expand; lit p 5632; call trim
cmpi j 9; hs wide
set i 1; ld t p; out t 3; lx t p; out t 3; ly t p; out t 3; lz t p; out t 3; jmp success
wide: set i 7; jmp emitBytes
# Minimal signed length. Two leading bytes are redundant iff the high
# byte and the next sign bit are all zero or all one.
trim: set j 66; mov q p; add q j; addi q -1
trimLoop: lb t q; addi q -1; lb u q; shr u 7; shl t 1; or t u
cmpi t 0; eq redundant; lit u 511; cmp t u; ne trimmed
redundant: addi j -1; cmpi j 1; ne trimLoop
trimmed: ret

expandBoth: mov p a; lit q 5632; call expand
mov p b; lit q 5698; call expand
lit p 5632; lit q 5698; ret
integer: call expandBoth; cmpi tag 0; eq plus; cmpi tag 1; eq minus; cmpi tag 7; hs compareInt
lit t 5696; ld r t; shr r 15; lit t 5762; ld s t; shr s 15
mov n r; xor n s
cmpi r 0; eq posA; call negate
posA: cmpi s 0; eq posB; lit p 5698; call negate
posB: lit p 5764; set t 0; set j 33
clearR: st t p; addi p 2; addi j -1; cmpi j 0; ne clearR
cmpi tag 2; eq multiply; jmp divide
plus: call addWords; jmp packA
minus: call subWords
packA: lit p 5632
pack: call trim; set t 65; cmp j t; hs oom; set w 0; call copyAtom; jmp result
compareInt: call subWords; lit p 5632; call nonzero; cmpi i 0; eq equalInt
cmpi tag 7; eq false; lit p 5696; ld t p; shr t 15; cmpi t 0; eq false; jmp true
equalInt: cmpi tag 8; eq false; jmp true

addWords: set t 0; add t t
adcWords: set j 33
addLoop: ld t p; ld u q; adc t u; st t p; addi p 2; addi q 2
addi j -1; cmpi j 0; ne addLoop; ret
subWords: set t 0; sub t t; set j 33
subLoop: ld t p; ld u q; sbc t u; st t p; addi p 2; addi q 2
addi j -1; cmpi j 0; ne subLoop; ret
negate: set t 0; sub t t; set j 33
negLoop: set t 0; ld u p; sbc t u; st t p; addi p 2
addi j -1; cmpi j 0; ne negLoop; ret
nonzero: set j 33; set i 0
nzLoop: ld t p; or i t; addi p 2; addi j -1; cmpi j 0; ne nzLoop; ret
incWords: set j 33; set t 0; sub t t; set u 0
increment: ld t p; adc t u; st t p; addi p 2; addi j -1; cmpi j 0; ne increment; ret

# Unsigned shift/add with a sticky bit for a shifted-out multiplicand.
multiply: lit m 5698; set r 0
mulWord: ld l m; set k 16
mulBit: mov t l; set u 1; and t u; cmpi t 0; eq shiftA
cmpi r 0; ne oom; lit p 5764; lit q 5632; call addWords
set t 0; adc t t; cmpi t 0; ne oom
shiftA: lit p 5632; mov q p; call addWords; set t 0; adc t t; or r t
shr l 1; addi k -1; cmpi k 0; ne mulBit
addi m 2; lit t 5762; cmp m t; lo mulWord
lit p 5828; ld t p; cmpi t 0; ne oom
lit p 5764; jmp signResult

# Restoring division. A is both the incoming dividend and outgoing
# quotient. A's outgoing carry shifts into the low bit of R.
divide: lit p 5698; call nonzero; cmpi i 0; eq zero; lit m 528
divBit: lit p 5632; mov q p; call addWords
lit p 5764; mov q p; call adcWords
lit p 5828; lit q 5762
compareR: ld t p; ld u q; cmp t u; lo nextBit; ne subtractB
addi p -2; addi q -2; lit t 5764; cmp p t; hs compareR
subtractB: lit p 5764; lit q 5698; call subWords
lit p 5632; ld t p; addi t 1; st t p
nextBit: addi m -1; cmpi m 0; ne divBit
cmpi tag 5; eq truncRem; cmpi tag 4; eq quotient
cmpi n 0; eq noAdjust; lit p 5764; call nonzero; cmpi i 0; eq noAdjust
lit p 5632; call incWords; lit p 5698; lit q 5764; call subWords
cmpi tag 6; ne quotient; lit p 5698; mov n s; jmp signResult
noAdjust: cmpi tag 6; ne quotient
truncRem: lit p 5764; mov n r; jmp signResult
quotient: lit p 5632
signResult: cmpi n 0; eq pack; mov m p; call negate; mov p m; jmp pack
