# Data nodes use the same two traced slots as pairs. I/B/List/Map
# wrap the corresponding constant, Constr pairs its integer and field list.
checkData: cmpi i 7; lo typeError; cmpi i 11; eq typeError; cmpi i 13; hs typeError; ret
chooseData: call checkData; pop d; pop f; pop g
cmpi i 9; eq second; cmpi i 12; eq third; mov v d; cmpi i 10; eq returning
mov v f; cmpi i 7; eq returning; mov v g; jmp returning
dPair: call checkData; mov i k; call checkData; jmp makePair
dConstr: cmpi i 0; ne typeError; mov p b; call dataList; set w 9; jmp pair
dMap: mov p a; call pairList; set w 12; jmp unaryData
dList: mov p a; call dataList; set w 10; jmp unaryData
dInt: cmpi i 0; ne typeError; set w 7; jmp unaryData
dBytes: call isBytes; set w 8
unaryData: call cell; sx a x; jmp result
# mkCons and the image validator enforce the outer tag. A map must
# additionally have Data in both slots of every pair.
dataList: set t 7; jmp checkList
pairList: set t 6; call checkList
mapPairs: ld i p; cmpi i 5; eq validList
lx q p; lx i q; ld i i; call checkData; ly i q; ld i i; call checkData
ly p p; jmp mapPairs
checkList: ld i p; call listCheck; lz i p; cmp i t; ne typeError
validList: ret
unConstr: call checkData; cmpi i 9; ne evalError; ly b a; lx a a
makePair: set w 4; jmp pair
unMap: call checkData; cmpi i 12; jmp unwrap
unList: call checkData; cmpi i 10; jmp unwrap
unI: call checkData; cmpi i 7; jmp unwrap
unB: call checkData; cmpi i 8
unwrap: ne evalError; jmp firstField

# Structural equality, including map ordering. Traverse lists by looping
# over tails, recursing only on nested values. No serialization limit.
# Return the equality flag through every call. pop and ret preserve it.
equalsData: call checkData; mov i k; call checkData; call equalNode; eq true; jmp false
equalNode: cmp a b; eq compared; ld i a; ld k b; cmp i k; ne compared
cmpi i 0; eq cmpInt; cmpi i 1; eq cmpBS; cmpi i 5; eq compared
cmpi i 4; eq cmpPair; cmpi i 6; eq cmpPair; cmpi i 9; eq cmpPair
lx a a; lx b b; jmp equalNode
cmpPair: ly t a; push t 1; ly t b; push t 1; lx a a; lx b b; call equalNode
pop b; pop a; ne compared; jmp equalNode
cmpInt: call expandBoth; set j 66; jmp cmpPayload
cmpBS: lz j a; lz i b; cmp i j; ne compared; mov p a; mov q b; addi p 12; addi q 12
cmpPayload: cmpi j 0; eq compared; lb t p; lb u q; cmp t u; ne compared
addi p 1; addi q 1; addi j -1; jmp cmpPayload
compared: ret

# Two passes keep the full scratch bank free. Count, allocate exactly once,
# then replay into the new byte string. The second pass cannot collect.
serialize: call checkData; push a 1; set q 0; lit s 5120; set r 0; call encode; pop a
mov h q; call allocBytes; set r 1; call encode; jmp result
put: cmp q s; hs oom; cmpi r 0; eq countByte; sb t q
countByte: addi q 1; ret
# k is major type shifted by five, i is a small unsigned argument.
header: cmpi i 24; hs extendedHdr; mov t k; or t i; jmp put
extendedHdr: lit u 256; cmp i u; hs twoByte
set t 24; or t k; call put; mov t i; jmp put
twoByte: set t 25; or t k; call put; mov t i; shr t 8; call put; mov t i; jmp put
encode: ld i a; cmpi i 7; eq encodeInt; cmpi i 8; eq encodeBS
cmpi i 9; eq encodeConstr; lx a a; cmpi i 10; eq fieldsHeader
set k 160; mov p a; set i 0
count: ld t p; cmpi t 5; eq counted; addi i 1; ly p p; jmp count
counted: call header; jmp elements
encodeConstr: lx d a; mov p d; call bounded; ly a a; set k 192
cmpi i 7; lo shortTag; set t 128; cmp i t; hs generalTag
lit t 1273; add i t; jmp tagHeader
shortTag: set t 121; add i t
tagHeader: call header; jmp fieldsHeader
generalTag: set t 216; call put; set t 102; call put; set t 130; call put
# General-tag constructors carry the original integer and fields.
push a 1; mov a d; call encodeIntegerAtom; pop a
fieldsHeader: ld t a; cmpi t 5; eq empty; set t 159; call put; call elements
endIndef: set t 255; jmp put
empty: set t 128; jmp put
elements: ld t a; cmpi t 5; eq compared
ly t a; push t 1; lx a a; ld t a; cmpi t 4; ne element
ly t a; push t 1; lx a a; call encode; pop a
element: call encode; pop a; jmp elements
# The same chunk loop drives the count and emission passes.
encodeBS: lx a a; lz i a; mov p a; addi p 12; set k 64
cmp k i; hs chunk; set t 95; call put; mov j i
chunks: mov i k; cmp j k; hs fullChunk; mov i j
fullChunk: sub j i; call chunk; cmpi j 0; ne chunks; jmp endIndef
chunk: call header
bytes: cmpi i 0; eq compared; lb t p; call put; addi p 1; addi i -1; jmp bytes

# For a negative integer the encoded magnitude is its one's complement.
encodeInt: lx a a
encodeIntegerAtom: lz j a; mov p a; addi p 12; add p j; addi p -1
lb t p; shr t 7; mov k t; shl k 5; set l 0; sub l t; set t 255; and l t
strip: lb i p; xor i l; cmpi i 0; ne mag; cmpi j 1; eq mag
addi p -1; addi j -1; jmp strip
mag: cmpi j 1; eq header; cmpi j 9; hs bignum
set t 25; set m 2; cmpi j 2; eq intHeader
set t 26; set m 4; cmpi j 5; lo intHeader; set t 27; set m 8
intHeader: or t k; call put; set t 0
pad: cmp m j; eq magnitude; call put; addi m -1; jmp pad
bignum: set t 194; cmpi k 0; eq bigTag; set t 195
bigTag: call put; mov i j; set k 64; call header
magnitude: lb t p; xor t l; call put; addi p -1; addi j -1; cmpi j 0; ne magnitude; ret
