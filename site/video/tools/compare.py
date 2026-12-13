# Compare two renders of the same source frame by frame. Deterministic content matches; a frame where a layer
# dropped out in one render (a compositor glitch) does not.
#   swift tools/luma.swift a.mp4 > /tmp/a.txt; swift tools/luma.swift b.mp4 > /tmp/b.txt; python3 tools/compare.py /tmp/a.txt /tmp/b.txt
import sys
A = [list(map(int, l.split()[1:])) for l in open(sys.argv[1])]
Bm = [list(map(int, l.split()[1:])) for l in open(sys.argv[2])]
GW, BX, BY = 96, 12, 9
LIMIT = float(sys.argv[3]) if len(sys.argv) > 3 else 8   # per-block mean luma difference that counts as a glitch
bad = []
for i, (a, b) in enumerate(zip(A, Bm)):
    worst = 0
    for by in range(6):
        for bx in range(8):
            s = sum(abs(a[(by * BY + y) * GW + bx * BX + x] - b[(by * BY + y) * GW + bx * BX + x]) for y in range(BY) for x in range(BX)) / (BX * BY)
            worst = max(worst, s)
    if worst > LIMIT: bad.append((i, worst))
for i, w in bad: print(f"frame {i} t={i / 30:.2f}s differs by {w:.1f} in its worst block")
print(f"{min(len(A), len(Bm))} frames compared, {len(bad)} differ")
