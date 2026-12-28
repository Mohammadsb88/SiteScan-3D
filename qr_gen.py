"""Minimal pure-Python QR code generator (Byte mode, ECC-L, Version 1-6) -> SVG."""

# Compact Reed-Solomon + QR matrix encoder for pairing URLs up to ~100 bytes.
_EXP = [1] * 512
_LOG = [0] * 256
_v = 1
for _i in range(255):
    _EXP[_i] = _v
    _EXP[_i + 255] = _v
    _LOG[_v] = _i
    _v = (_v << 1) ^ (0x11D if _v & 0x80 else 0)


def _gf_mul(a, b):
    if a == 0 or b == 0:
        return 0
    return _EXP[_LOG[a] + _LOG[b]]


def _rs_gen(nsym):
    g = [1]
    for i in range(nsym):
        ng = [0] * (len(g) + 1)
        a = _EXP[i]
        for j, c in enumerate(g):
            ng[j] ^= c
            ng[j + 1] ^= _gf_mul(c, a)
        g = ng
    return g


def _rs_encode(data, nsym):
    gen = _rs_gen(nsym)
    res = list(data) + [0] * nsym
    for i in range(len(data)):
        coef = res[i]
        if coef != 0:
            for j in range(1, len(gen)):
                res[i + j] ^= _gf_mul(gen[j], coef)
    return res[len(data):]


# Version -> (total_data_codewords_L, ec_codewords_per_block, align_centers)
_VERSIONS = {
    1: (19, 7, []),
    2: (34, 10, [6, 18]),
    3: (55, 15, [6, 22]),
    4: (80, 20, [6, 26]),
    5: (108, 26, [6, 30]),
    6: (136, 18, [6, 34]),  # 2 blocks of 68+18
}


def make_qr_matrix(text):
    raw = text.encode("utf-8")
    ver = None
    for v in range(1, 7):
        cap = _VERSIONS[v][0] - 2  # byte mode header (4 + 8 + 4 bits = 2 bytes overhead)
        if len(raw) <= cap:
            ver = v
            break
    if ver is None:
        return None

    total_data, ec_per_blk, aligns = _VERSIONS[ver]
    bits = []

    def push_bits(val, n):
        for i in range(n - 1, -1, -1):
            bits.append((val >> i) & 1)

    push_bits(0b0100, 4)  # Byte mode
    push_bits(len(raw), 8)
    for b in raw:
        push_bits(b, 8)
    # Terminator
    rem = total_data * 8 - len(bits)
    push_bits(0, min(4, rem))
    while len(bits) % 8 != 0:
        bits.append(0)
    data_cw = [0] * (len(bits) // 8)
    for i in range(len(data_cw)):
        val = 0
        for b in range(8):
            val = (val << 1) | bits[i * 8 + b]
        data_cw[i] = val
    pad_bytes = [0xEC, 0x11]
    pi = 0
    while len(data_cw) < total_data:
        data_cw.append(pad_bytes[pi % 2])
        pi += 1

    if ver == 6:
        b1 = data_cw[:68]
        b2 = data_cw[68:]
        e1 = _rs_encode(b1, ec_per_blk)
        e2 = _rs_encode(b2, ec_per_blk)
        codewords = []
        for i in range(68):
            codewords.append(b1[i])
            codewords.append(b2[i])
        for i in range(ec_per_blk):
            codewords.append(e1[i])
            codewords.append(e2[i])
    else:
        codewords = data_cw + _rs_encode(data_cw, ec_per_blk)

    size = 17 + 4 * ver
    mat = [[None] * size for _ in range(size)]
    reserved = [[False] * size for _ in range(size)]

    def set_mod(r, c, val, res=True):
        if 0 <= r < size and 0 <= c < size:
            mat[r][c] = 1 if val else 0
            if res:
                reserved[r][c] = True

    def finder(r0, c0):
        for dr in range(-1, 8):
            for dc in range(-1, 8):
                r, c = r0 + dr, c0 + dc
                if 0 <= r < size and 0 <= c < size:
                    in_outer = 0 <= dr <= 6 and 0 <= dc <= 6
                    on_border = dr in (0, 6) or dc in (0, 6)
                    in_center = 2 <= dr <= 4 and 2 <= dc <= 4
                    set_mod(r, c, in_outer and (on_border or in_center))

    finder(0, 0)
    finder(0, size - 7)
    finder(size - 7, 0)

    for r in aligns:
        for c in aligns:
            if reserved[r][c]:
                continue
            for dr in range(-2, 3):
                for dc in range(-2, 3):
                    set_mod(r + dr, c + dc, abs(dr) == 2 or abs(dc) == 2 or (dr == 0 and dc == 0))

    for i in range(8, size - 8):
        if not reserved[6][i]:
            set_mod(6, i, i % 2 == 0)
        if not reserved[i][6]:
            set_mod(i, 6, i % 2 == 0)

    set_mod(size - 8, 8, 1)

    # Reserve format info
    for i in range(9):
        if i != 6:
            reserved[8][i] = True
            reserved[i][8] = True
    for i in range(8):
        reserved[8][size - 1 - i] = True
        reserved[size - 1 - i][8] = True

    # Place data bits
    all_bits = []
    for cw in codewords:
        for b in range(7, -1, -1):
            all_bits.append((cw >> b) & 1)

    bi = 0
    col = size - 1
    up = True
    while col > 0:
        if col == 6:
            col -= 1
        rows = range(size - 1, -1, -1) if up else range(size)
        for r in rows:
            for dc in (0, -1):
                c = col + dc
                if not reserved[r][c]:
                    bit = all_bits[bi] if bi < len(all_bits) else 0
                    bi += 1
                    # Mask pattern 0: (r + c) % 2 == 0
                    mat[r][c] = bit ^ (1 if (r + c) % 2 == 0 else 0)
        up = not up
        col -= 2

    # Format info for ECC=L (01), Mask=0 (000) -> 01000 -> BCH = 0x77C4 (111011111000100)
    fmt = 0x77C4
    for i in range(6):
        bit = (fmt >> (14 - i)) & 1
        mat[8][i] = bit
        mat[size - 1 - i][8] = bit
    mat[8][7] = (fmt >> 8) & 1
    mat[size - 7][8] = (fmt >> 8) & 1
    mat[8][8] = (fmt >> 7) & 1
    mat[8][size - 8] = (fmt >> 7) & 1
    for i in range(7):
        bit = (fmt >> (6 - i)) & 1
        mat[6 - i if i > 0 else 7][8] = bit
        mat[8][size - 7 + i] = bit

    return mat


def qr_svg(text, box=6):
    mat = make_qr_matrix(text)
    if mat is None:
        return ""
    n = len(mat)
    pad = 2 * box
    dim = n * box + 2 * pad
    rects = []
    for r in range(n):
        for c in range(n):
            if mat[r][c]:
                rects.append(f'<rect x="{pad + c * box}" y="{pad + r * box}" width="{box}" height="{box}"/>')
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {dim} {dim}" '
        f'width="{dim}" height="{dim}" shape-rendering="crispEdges">'
        f'<rect width="100%" height="100%" fill="#ffffff"/>'
        f'<g fill="#0f172a">{"".join(rects)}</g></svg>'
    )
