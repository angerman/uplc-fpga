# Register convention in assemble.py. env through y are traced object
# references (zero means absent). base..pool survive all transitions.
set env 0; set v 0; call clear; lit sp 6144
input t 0; cmpi t 16; lo bad
set p 0; ld i p; lit j 0x4955; cmp i j; ne bad
lx i p; lit j 0x474d; cmp i j; ne bad
ly i p; cmpi i 1; ne bad
lz node p; set p 8
ld ints p; lit j 513; cmp ints j; hs bad; cmp node ints; hs bad
lx aux p; set j 129; cmp aux j; hs bad
ly pool p; lit j 257; cmp pool j; hs bad
lz base p; lit j 1025; cmp base j; hs bad
mov s ints; shl ints 2; addi ints 8; addi ints 8
shl aux 3; add aux ints; shl pool 1; add pool aux; add base pool
cmp base t; ne bad
addi base 1; shr base 1; shl base 1; mov hp base
# Validate the entire image, including unforced terms. Both encoders
# emit constants children first. Each child must have an earlier ID, so
# one byte per node in the idle result bank suffices to prove the shape.
# 0..7 = element tag, bit 3 = pair other than (Data,Data), bit 4 = list
# of that type. A list inherits bit 3 from any such pair. 31 = nonconstant.
push node 0; set node 0; lit r 5632
validate: call decode; set u 31
cmpi m 9; hs checkCase
cmpi m 8; eq checkFields
cmpi m 4; eq checkConst
cmpi m 3; eq checkTwo
cmpi m 1; lo checked
cmpi m 6; hs checked
jmp checkOne
checkCase: ne bad; addi k 1; jmp checkAux
checkFields: set t 255; and j t; cmpi j 16; hs bad; mov k j
checkAux: add i k; shl i 1; add i aux; cmp pool i; lo bad; jmp checked
checkConst: cmpi l 14; hs bad; call elementType; dispatch l
jmp checkInt; jmp checkBytes; jmp checked; jmp checkBool; jmp checkPair
jmp checkNil; jmp checkCons; jmp checkInt; jmp checkBytes; jmp checkDataList
jmp checkDataList; jmp checkBig; jmp checkMap; jmp checkBytes
checkBool: cmpi i 2; hs bad; jmp checked
checkBig: cmpi j 0; eq bad; set t 65; cmp j t; hs bad
checkBytes: add i j; add i pool; input t 0; cmp t i; lo bad; jmp checked
checkInt: shl i 3; add i ints; cmp i aux; hs bad; jmp checked
checkNil: cmpi i 8; hs bad; mov u i; addi u 8; addi u 8; jmp checked
checkPair: call children; cmpi i 7; ne otherPair; cmpi j 7; eq checked
otherPair: set u 14; jmp checked
checkCons: call children; cmpi j 16; lo bad; mov u j
cmpi i 16; lo scalarHead; set i 5
scalarHead: cmpi i 14; ne matchHead; or u i
matchHead: set t 7; and i t; and j t; cmp i j; ne bad; jmp checked
checkMap: set k 22; jmp checkShape
checkDataList: set k 23
checkShape: call shape; cmp i k; ne bad; jmp checked
children: call shape; mov t i; mov i j; call shape; mov j i; mov i t; ret
shape: cmp i node; hs bad; add i r; lb i i; cmpi i 31; eq bad; ret
checkTwo: cmp j s; hs bad
checkOne: cmp i s; hs bad
checked: mov t r; add t node; sb u t; addi node 1; cmp node s; lo validate
mov p aux
validateAux: cmp p pool; eq validated
ld i p; cmp i s; hs bad; addi p 2; jmp validateAux
validated: pop node
# Parse the entire argument block before running the program. Each value
# becomes the argument of a synthetic outer Apply, last argument deepest.
input s 1; cmpi s 0; eq compute
cmpi s 2; lo badArgs; lit t 513; cmp s t; hs badArgs
lit p 5120; add s p; lb t p; cmpi t 0; ne badArgs
addi p 1; lb n p; cmpi n 17; hs badArgs; addi p 1; mov r n
argLoop: cmpi n 0; eq argEnd
cmp p s; hs badArgs; lb l p; addi p 1
cmpi l 1; eq argInt; cmpi l 2; eq argBool; cmpi l 3; eq argUnit
cmpi l 4; ne badArgs
lb j p; addi p 1; lb t p; addi p 1; shl t 8; or j t
lit t 513; cmp j t; hs badArgs; set w 1; jmp argBytes
argInt: set w 0; set j 8
argBytes: mov t p; add t j; cmp s t; lo badArgs; call copyAtom; jmp argReady
argBool: cmp p s; hs badArgs; lb i p; addi p 1; cmpi i 2; hs badArgs; set w 3; call cell; sz i x; jmp argReady
argUnit: set w 2; call cell
argReady: push x 1; addi n -1; jmp argLoop
argEnd: cmp p s; ne badArgs
install: cmpi r 0; eq compute
pop f; set g 0; set l 5; call frame; out t 4; addi r -1; jmp install

# Decode UIMG in place. i and j are the two 12-bit operands, k is bits
# 23:16, l the constant kind, m the opcode, n the full upper half.
decode: mov p node; shl p 2; addi p 8; addi p 8
ld i p; lx n p; mov m n; shr m 12; mov l n; shr l 8; set t 15; and l t
mov k n; set t 255; and k t
mov j i; shr j 12; mov t k; shl t 4; or j t; shl i 4; shr i 4; ret

clear: set a 0; set b 0; set c 0; set d 0; set f 0; set g 0; set x 0; set y 0; ret
compute: out t 4; call clear; set v 0; call decode; dispatch m
jmp variable; jmp closure; jmp closure; jmp application; jmp constant
jmp force; jmp evalError; jmp builtin; jmp constr; jmp case
variable: mov f env
lookup: cmpi f 0; eq evalError; cmpi i 1; eq found; ly f f; addi i -1; jmp lookup
found: lx v f; jmp returning
closure: set w 16; sub w m; call cell; sx env x; sz i x; jmp result
application: set l 1; mov f env; call frame; sz j q; mov node i; jmp compute
force: set l 0; call frame; mov node i; jmp compute
constant: call materialize; jmp result
constr: mov r n; shr r 4; set t 255; and r t; and j t; mov f env
moreFields: cmpi j 0; eq constructed
set l 3; call frame; sz i q; addi q 8; st j q; sx r q; jmp auxTerm
constructed: set w 16; call cell; sx g x; sz r x; jmp result
case: mov f env; set l 4; call frame; sz i q; addi q 8; st k q
auxTerm: shl i 1; add i aux; ld node i; jmp compute
# Kont frame: kind, two roots, three scalar slots.
frame: lit t 7157; cmp sp t; hs oom; mov q sp; addi sp 12
st l q; sx f q; sy g q; out t 7; ret
result: mov v x
returning: out t 4; call clear; set env 0; lit t 6144; cmp sp t; eq finish
addi sp -12; out t 8
ld l sp; lx f sp; ly g sp; lz i sp; mov q sp; addi q 8; ld j q; lx r q
dispatch l
jmp forced; jmp argument; jmp apply; jmp field; jmp branch; jmp external
jmp supplied
forced: ld l v; cmpi l 15; eq delayed; set t 41; cmp l t; lo typeError
mov w l; addi w -1; cmp w t; hs forcedMore
lz tag v; call signature; jmp makeBuiltin
forcedMore: lz tag v; jmp makeBuiltin
delayed: lx env v; lz node v; jmp compute
argument: mov env f; mov f v; set l 2; call frame; mov node i; jmp compute
field: mov env f; set w 17; call cell; sx v x; sy g x; mov g x
addi i 1; addi j -1; jmp moreFields
branch: ld t v; cmpi t 16; ne typeError; lz t v; cmp t j; hs evalError
mov env f; add i t; addi i 1; lx g v
fields: cmpi g 0; eq auxTerm
lx f g; ly g g; set l 6; call frame; jmp fields
external: out t 4; out t 4
supplied: mov t v; mov v f; mov f t
apply: ld l f; cmpi l 14; ne applyBuiltin
lz node f; set w 17; call cell; sx v x; lx t f; sy t x; mov env x; jmp compute

# Recursive constant materialization does not take CEK transitions.
child: mov node i; call decode
materialize: dispatch l
jmp intConst; jmp bytesConst; jmp scalar; jmp scalar; jmp pairConst
jmp scalar; jmp pairConst; jmp dataInt; jmp dataBytes; jmp dataConstr
jmp unaryConst; jmp bigConst; jmp unaryConst; jmp stringConst
scalar: mov w l; call cell; sz i x; ret
pairConst: push l 0; push j 0; call child; pop i; push x 1; call child
mov y x; pop x; pop w; jmp constPair
unaryConst: push l 0; call child; pop w; jmp wrap
dataConstr: push k 0; call child; mov y x; pop i; call smallInt
set w 9
# Inherit the tail tag in cons cells. Other two-edge records ignore +6.
constPair: push a 1; mov a x; call cell; sx a x; sy y x; lz t y; sz t x; pop a; ret
dataInt: call intConst; set w 7; jmp wrap
dataBytes: call bytesConst; set w 8
wrap: mov y x; call cell; sx y x; ret
intConst: shl i 3; mov p ints; add p i; set j 8; set w 0; jmp copyAtom
stringConst: mov w l; jmp poolAtom
bigConst: set w 0; jmp poolAtom
bytesConst: set w 1
poolAtom: mov p pool; add p i
copyAtom: mov h j; call alloc; mov q x; addi q 12
copy: cmpi j 0; eq copied; lb t p; sb t q; addi p 1; addi q 1; addi j -1; jmp copy
copied: ret
smallInt: set w 0; set h 2; call alloc; mov t x; addi t 12; st i t; ret

finish: ld l v; cmpi l 0; eq finishInt; cmpi l 1; eq finishBytes
set i 3; cmpi l 2; eq success
set i 2; cmpi l 3; eq scalarResult
set i 6; cmpi l 16; ne success; set i 5
scalarResult: lz t v; out t 9
success: out i 1; set t 0; out t 0
finishBytes: set i 4; lz j v; lit t 257; cmp j t; hs oom; mov p v; addi p 12
emitBytes: out j 2; lit q 5632; call copy; jmp success
evalError: set t 1; out t 0
typeError: set t 2; out t 0
zero: set t 3; out t 0
oom: set t 4; out t 0
bad: set t 5; out t 0
unsupported: out tag 9; set t 6; out t 0
badArgs: set t 7; out t 0
