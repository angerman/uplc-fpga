"""Convert raw oracle fixtures to XIP mailbox and streaming test records."""

from pathlib import Path

# id -> (verification key bytes, signature bytes, k, packed z bytes)
PARAMETERS = {
    224: (32, 7856, 1, 0),
    225: (897, 666, 1, 0),
    226: (1312, 2420, 4, 2304),
    227: (1952, 3309, 6, 3200),
    228: (2592, 4627, 8, 4480),
}


def pack(tag, pk, sig):
    vk_size, sig_size, k, z_size = PARAMETERS[tag]
    assert len(pk) == vk_size and len(sig) == sig_size
    z = sig[8*k:8*k + z_size]
    return pk + sig + z * (k-1)


def vectors():
    for line in Path(__file__).with_suffix(".txt").read_text().splitlines():
        tag, msg, pk, sig = line.split()
        tag = int(tag)
        pk, sig = bytes.fromhex(pk), bytearray.fromhex(sig)
        for valid in (1, 0):
            if not valid:
                sig[85] ^= 1
            yield tag, msg, pack(tag, pk, sig), valid


if __name__ == "__main__":
    for tag, msg, stream, valid in vectors():
        print(tag, msg, stream.hex(), 0, valid, "-")
