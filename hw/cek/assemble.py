"""Assemble the private, fixed CEK control store. Labels are absolute states."""
from pathlib import Path

root = Path(__file__).parent
regs = 'env v a b c d f g x y t u i j k l m n p q r s w h tag node base hp sp ints aux pool'.split()
ops = ('mov add sub cmp adc sbc and or xor shl shr addi cmpi '
       'ld lx ly lz st sx sy sz lb sb push pop ret input out '
       'dispatch peek poke lit').split()
branches = 'jmp call eq ne lo hs'.split()
# Scratch bank addresses are single-word reads of the engine's constant
# ports. Keep lit syntax so block boundaries stay visible in the source.
scratch_ports = {5632: 16, 5696: 17, 5698: 18, 5762: 19, 5764: 20, 5828: 21}
labels = {}
code = []
for src in ('cek', 'arena', 'builtins', 'integer', 'data'):
    for line in (root / (src + '.uc')).read_text().splitlines():
        for stmt in line.split('#')[0].split(';'):
            tokens = stmt.split()
            if not tokens:
                continue
            if tokens[0].endswith(':'):
                name = tokens.pop(0)[:-1]
                assert name not in labels, name
                labels[name] = len(code)
            if tokens:
                if tokens[0] == 'lit' and tokens[2].isdigit() and int(tokens[2]) in scratch_ports:
                    tokens = ['input', tokens[1], str(scratch_ports[int(tokens[2])])]
                code.append(tokens)
                if tokens[0] == 'lit':
                    code.append(['word', tokens[2]])

def reg(name):
    return regs.index(name)

def imm(name, limit):
    value = labels[name] if name in labels else int(name, 0)
    assert 0 <= value < limit, name
    return value

def encode(op, *args):
    if op == 'word':
        return imm(args[0], 65536)
    if op in branches:
        return ((10 + branches.index(op)) << 12) | imm(args[0], 4096)
    if op == 'set':
        return 0x8000 | (imm(args[1], 256) << 5) | reg(args[0])
    field = 0
    if op == 'addi':
        assert -16 <= int(args[1]) <= 15
        field = int(args[1]) & 31
    elif op in ('cmpi', 'shl', 'shr', 'input', 'out', 'push'):
        field = imm(args[1], 32)
    elif op == 'ret':
        return ops.index(op) << 10
    elif op not in ('pop', 'dispatch', 'lit'):
        field = reg(args[1])
    return (ops.index(op) << 10) | (field << 5) | reg(args[0])

words = [encode(*row) for row in code]
print('CEK states:', len(words))
assert len(words) <= 2048
(root / 'cek.hex').write_text(''.join(f'{w:04x}\n' for w in words))
(root / 'build').mkdir(exist_ok=True)
(root / 'build/labels').write_text(''.join(f'{pc:04x} {s}\n' for s, pc in labels.items()))
