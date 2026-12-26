# Partials hold one argument and the previous partial. Kinds 41/42
# owe forces, 31..36 count term arguments still required.
builtin: mov tag i; set t 255; and tag t; call signature
cmpi i 0; eq makeBuiltin; mov w i
makeBuiltin: call cell; sz tag x; jmp result
signature: set i 0; set w 32
cmpi tag 10; lo sigDone
set t 73; cmp tag t; hs extended
mov t tag; addi t -10; dispatch t
jmp sigDone; jmp sigDone; jmp ternary; jmp unary; jmp sigDone
jmp sigDone; jmp sigDone; jmp sigDone; jmp shaSig; jmp xipOne
jmp blakeSig; jmp xipThree; jmp unsupported; jmp unsupported; jmp unsupported; jmp unsupported
jmp ifSig; jmp once; jmp once; jmp twiceOne; jmp twiceOne
jmp twiceThree; jmp once; jmp onceOne; jmp onceOne; jmp onceOne
jmp chooseSig; jmp sigDone; jmp unary; jmp unary; jmp unary; jmp unary
jmp unary; jmp unary; jmp unary; jmp unary; jmp unary
jmp sigDone; jmp sigDone; jmp unary; jmp unary; jmp unary
jmp xipThree; jmp xipThree
jmp xipSig; jmp xipOne; jmp xipSig; jmp xipSig; jmp xipOne; jmp xipOne; jmp xipSig
jmp xipSig; jmp xipOne; jmp xipSig; jmp xipSig; jmp xipOne; jmp xipOne; jmp xipSig
jmp xipSig; jmp xipSig; jmp xipSig; jmp xipOne; jmp blakeSig
extended: set t 86; cmp tag t; eq xipOne
set t 224; cmp tag t; lo unsupported; set t 229; cmp tag t; hs unsupported
xipThree: set w 33; jmp xipSig
xipOne: set w 31
xipSig: input t 5; jmp available
shaSig: input t 3; jmp hashSig
blakeSig: input t 4
hashSig: set w 31
available: cmpi t 0; eq unsupported
sigDone: ret
chooseSig: set i 41; set w 36; ret
twiceOne: set i 42; jmp unary
onceOne: set i 41
unary: set w 31; ret
once: set i 41; ret
twiceThree: set i 42; jmp ternary
ifSig: set i 41
ternary: set w 33; ret

applyBuiltin: cmpi l 31; lo typeError; set t 37; cmp l t; hs typeError
lz tag f; cmpi l 31; eq saturated
mov w l; addi w -1; call cell; sz tag x; sx v x; sy f x; jmp result
saturated: push v 1; set j 1
unroll: lx t f; cmpi t 0; eq unpack; push t 1; ly f f; addi j 1; jmp unroll
unpack: pop a; ld i a; set f 0; set g 0; set v 0
cmpi j 1; eq invoke; pop b; ld k b; cmpi j 2; eq invoke; pop c
invoke: cmpi tag 10; lo integer
set t 52; cmp tag t; hs highBuiltin
mov t tag; addi t -10; dispatch t
jmp append; jmp consByte; jmp slice; jmp length; jmp index
jmp compareBytes; jmp compareBytes; jmp compareBytes; jmp hash; jmp xip
jmp hash; jmp xip; jmp unsupported; jmp unsupported; jmp unsupported; jmp unsupported
jmp condition; jmp unit; jmp trace; jmp fst; jmp snd
jmp chooseList; jmp cons; jmp head; jmp tail; jmp null
jmp chooseData; jmp dConstr; jmp dMap; jmp dList; jmp dInt; jmp dBytes
jmp unConstr; jmp unMap; jmp unList; jmp unI; jmp unB
jmp equalsData; jmp dPair; jmp nil; jmp nil; jmp serialize
highBuiltin: set t 72; cmp tag t; eq hash; jmp xip

condition: cmpi i 3; ne typeError; lz t a; cmpi t 0; eq third; jmp second
trace: cmpi i 13; ne typeError; jmp second
unit: cmpi i 2; ne typeError
second: mov v b; jmp returning
third: mov v c; jmp returning
fst: cmpi i 4; ne typeError
firstField: lx v a; jmp returning
snd: cmpi i 4; ne typeError
secondField: ly v a; jmp returning
listCheck: cmpi i 5; eq listOK; cmpi i 6; ne typeError
listOK: ret
chooseList: call listCheck; cmpi i 5; eq second; jmp third
# Map constant kind l to its UIMG list tag u. BigInt materializes as Int.
elementType: mov u l; cmpi l 2; lo typed; cmpi l 4; lo unitBool
set u 6; eq typed; set u 5; cmpi l 7; lo typed
set u 0; cmpi l 11; eq typed; set u 2; cmpi l 13; eq typed; set u 7
typed: ret
unitBool: addi u 1; ret
cons: cmpi i 14; hs typeError; mov l i; mov i k; call listCheck; call elementType
lz i b; cmp i u; ne typeError; set w 6
pair: call cell; sx a x; sy b x; sz i x; jmp result
head: call nonempty; jmp firstField
tail: call nonempty; jmp secondField
nonempty: call listCheck; cmpi i 5; eq evalError; ret
null: call listCheck; cmpi i 5; eq true; jmp false
true: set i 1; jmp boolean
false: set i 0
boolean: set w 3
scalarCell: call cell; sz i x; jmp result
nil: cmpi i 2; ne typeError; set i 56; sub i tag; set w 5; jmp scalarCell
isBytes: cmpi i 1; ne typeError; ret
bothBytes: cmpi k 1; ne typeError; jmp isBytes
length: call isBytes; lz i a
short: call smallInt; jmp result
append: call bothBytes; lz h a; jmp concatenate
consByte: cmpi k 1; ne typeError; mov p a; call bounded; lit t 256; cmp i t; hs evalError; set h 1
concatenate: lz t b; add h t; call allocBytes
cmpi tag 11; eq prefix; mov p a; addi p 12; lz j a; call copy; jmp suffix
prefix: sb i q; addi q 1
suffix: mov p b; addi p 12; lz j b; call copy; jmp result
index: call isBytes; mov p b; call bounded; lz t a; cmp i t; hs evalError
add i a; addi i 12; lb i i; jmp short
slice: ld i c; call isBytes; mov p a; call clamp; mov r i; mov p b; call clamp
lz n c; cmp n r; hs inSlice; mov r n
inSlice: sub n r; cmp n i; hs sliceLength; mov i n
sliceLength: mov h i; call allocBytes; mov p c; addi p 12; add p r
mov j i; call copy; jmp result
allocBytes: set w 1; call alloc; mov q x; addi q 12; ret
# Saturate a signed index to negative sentinel 65535 or [0,32767].
clamp: call bounded; mov t i; shr t 15; cmpi t 0; eq boundedDone; set i 0; ret
bounded: ld t p; cmpi t 0; ne typeError; lz j p; addi p 12; add p j
set i 0; addi p -1; lb t p; shr t 7; cmpi t 0; ne negative
boundLoop: lb t p; shl i 8; or i t; addi j -1; cmpi j 0; eq boundedDone
cmpi i 0; eq boundMore; set t 128; cmp i t; hs large; cmpi j 2; hs large
boundMore: addi p -1; jmp boundLoop
large: lit i 32767; ret
negative: lit i 65535
boundedDone: ret

compareBytes: call bothBytes; mov p a; mov q b; lz i a; lz j b; addi p 12; addi q 12
compareLoop: cmpi i 0; eq endCompare; cmpi j 0; eq endCompare
lb t p; lb u q; cmp t u; ne ordering
addi p 1; addi q 1; addi i -1; addi j -1; jmp compareLoop
endCompare: cmp i j
ordering: eq same; lo less; jmp false
same: cmpi tag 16; eq false; jmp true
less: cmpi tag 15; eq false; jmp true

hash: call bytesArg; out tag 10; out j 11
feed: cmpi j 0; eq waitHash; lb t p
ready: input u 6; cmpi u 0; eq ready; out t 12; addi p 1; addi j -1; jmp feed
waitHash: call waitDone
set j 32; set t 72; cmp tag t; ne drain; set j 28
drain: mov h j; call allocBytes
digest: input t 8; sb t q; out t 13; addi q 1; addi j -1; cmpi j 0; ne digest; jmp result

# Phase 2 mailbox. Single hashes are raw. Verification and group
# operations use a u16 length per operand, including integer scalars.
xip: out tag 10; set t 0; out t 14
cmpi tag 19; eq raw; set t 71; cmp tag t; eq raw
set t 86; cmp tag t; eq raw
set t 56; cmp tag t; eq scalarArg; set t 63; cmp tag t; ne firstArg
scalarArg: cmpi i 0; ne firstArg; mov p a; lit q 5632; call expand
lit p 5632; call trim; set t 33; cmp j t; hs evalError
set j 32; call packed; jmp nextArg
firstArg: mov p a; call mailboxArg
nextArg: cmpi b 0; eq launch; mov p b; call mailboxArg
cmpi c 0; eq launch; mov p c; call mailboxArg; jmp launch
raw: call bytesArg; call mailboxBytes
launch: out tag 16
call waitDone
input t 11; cmpi t 6; eq unsupported; cmpi t 0; ne evalError
input j 12; cmpi j 0; ne mailboxResult; input i 13; jmp boolean
mailboxResult: mov h j; call allocBytes; set p 0
readMailbox: out p 14; input t 10; sb t q; addi q 1; addi p 1
cmp p j; lo readMailbox; jmp result
bytesArg: call isBytes; mov p a; addi p 12; lz j a; ret
mailboxArg: ld i p; call isBytes; lz j p; addi p 12
packed: input t 9; lit u 1022; cmp t u; hs oom
out j 15; mov t j; shr t 8; out t 15
mailboxBytes: input t 9; add t j; lit u 1024; cmp t u; hs oom
sendByte: cmpi j 0; eq sent; lb t p; out t 15; addi p 1; addi j -1; jmp sendByte
sent: ret
waitDone: input t 7; cmpi t 0; eq waitDone; ret
