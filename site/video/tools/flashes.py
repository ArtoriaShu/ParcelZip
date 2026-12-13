# Find frames that drop out in a rendered promo: a whole layer missing, or a local glitch (a bright bar, a missing
# panel) that is there for a frame or two and then gone.
#   swift tools/luma.swift ../src/assets/guide/promo-zh.mp4 > /tmp/luma.txt && python3 tools/flashes.py /tmp/luma.txt
# luma.swift samples 96×54 luma values per frame. Shot starts below must match src/promo/PromoFilm.tsx.
import sys, statistics as st
GW, GH, BX, BY = 96, 54, 12, 9                     # 8×6 blocks of 12×9 samples
fr = [list(map(int, l.split()[1:])) for l in open(sys.argv[1])]
N = len(fr)
starts = [int(x) for x in (sys.argv[2] if len(sys.argv) > 2 else '0,318,530,662,858,1128,1254').split(',')]
def where(i):
    k = max(j for j in range(len(starts)) if starts[j] <= i); return f"S{k + 1}+{i - starts[k]}"
def blocks(f):
    return [sum(f[(by * BY + y) * GW + bx * BX + x] for y in range(BY) for x in range(BX)) / (BX * BY)
            for by in range(GH // BY) for bx in range(GW // BX)]
B = [blocks(f) for f in fr]
hits = []
for i in range(1, N - 1):
    for w in (1, 2):                                 # a glitch lasting one or two frames
        if i + w >= N: continue
        a, c = B[i - 1], B[i + w]                    # the frames around it
        for j in range(len(a)):
            if abs(a[j] - c[j]) > 3: continue        # the surroundings change too: real motion, not a glitch
            dev = min(abs(B[i + t][j] - (a[j] + c[j]) / 2) for t in range(w))
            if dev > 10:
                hits.append((i, w, j, dev)); break
seen = set()
for i, w, j, dev in hits:
    if i in seen: continue
    seen.update(range(i, i + w))
    print(f"frame {i}{'-' + str(i + w - 1) if w > 1 else ''} ({where(i)}) t={i / 30:.2f}s block {j} (row {j // 8}, col {j % 8}) off by {dev:.0f}")
print(f"{N} frames checked, {len(seen)} suspect frames")
