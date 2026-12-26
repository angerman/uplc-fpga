# Immutable records, in construction order. All edges point backwards.
# +0 kind (bit 7 marks), +2/+4 edges, +6 scalar, +8 size, +10
# forwarding address, +12 payload, final word repeats size for reverse walk.
# x <- new object of kind w, byte length h. Clobbers t,u,w,h.
cell: set h 0
alloc: set x 0; push w 0; push h 0
addi h 15; shr h 1; shl h 1
mov t hp; add t h; lit u 5121; cmp t u; lo room
call collect
mov t hp; add t h; lit u 5121; cmp t u; hs oom
room: mov x hp; mov hp t; addi t -2; st h t
mov t x; addi t 8; st h t; pop h; pop w
st w x; set t 0; sx t x; sy t x; sz h x; out t 5; ret

# Save every root, including nested constant materialization and partial
# applications. The control stack tags pointers in bit 15, never raw node IDs.
collect:
push env 1; push v 1; push a 1; push b 1; push c 1; push d 1
push f 1; push g 1; push y 1
input w 2
push i 0; push j 0; push k 0; push l 0; push m 0; push n 0
push p 0; push q 0; push r 0; push s 0; push h 0
set m 0; set n 0; call roots
mov i hp
markLoop: cmp i base; eq relocate
addi i -2; ld j i; addi i 2; sub i j
ld t i; set u 128; cmp t u; lo markLoop
addi n 1; call edges; jmp markLoop
relocate: out n 6; mov j base
forward: cmp i hp; eq fix
ld t i; set u 128; cmp t u; lo skip
mov p i; addi p 10; st j p
mov p i; addi p 8; ld p p; add j p
skip: addi i 8; ld p i; addi i -8; add i p; jmp forward
fix: set m 1; call roots; mov i base
fixLoop: cmp i hp; eq slide
ld t i; set u 128; cmp t u; lo skipFix
call edges
skipFix: addi i 8; ld p i; addi i -8; add i p; jmp fixLoop
slide: mov i base; mov j base
slideLoop: cmp i hp; eq gcDone
mov p i; addi p 8; ld p p; add p i
ld t i; set u 128; cmp t u; lo dead
sub t u; st t i
slideWord: ld t i; st t j; addi i 2; addi j 2; cmp i p; lo slideWord
dead: mov i p; jmp slideLoop
gcDone: mov hp j
pop h; pop s; pop r; pop q; pop p; pop n; pop m; pop l; pop k; pop j; pop i
pop y; pop g; pop f; pop d; pop c; pop b; pop a; pop v; pop env; ret

roots: set i 0
rootLoop: cmp i w; eq frames
peek t i; mov u t; shr u 15; cmpi u 0; eq skipRoot
shl t 1; shr t 1; call visit; lit u 32768; or t u; poke t i
skipRoot: addi i 1; jmp rootLoop
frames: lit i 6144
frameLoop: cmp i sp; eq visited
call edges; addi i 12; jmp frameLoop
edges: lx t i; call visit; sx t i; ly t i; call visit; sy t i; ret
visit: cmpi t 0; eq visited
cmpi m 0; ne resolve
ld u t; set h 128; or u h; st u t; ret
resolve: addi t 10; ld t t
visited: ret
