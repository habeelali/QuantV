"""Compare two rvbench JSON results (rvbench -o file.json on the board).

    python scripts/bench_compare.py before.json after.json

Prints every result present in both, with the change in percent. For cycles
and microseconds lower is better; for MB/s, iter/s and CoreMark/MHz higher is
better. The last column says which way the change went.
"""
import json
import sys

HIGHER_IS_BETTER = {"MB/s", "iter/s", "CoreMark/MHz"}


def load(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    return data, {(r["section"], r["name"]): r for r in data["results"]}


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__.strip().splitlines()[2].strip())
    (a_meta, a), (b_meta, b) = load(sys.argv[1]), load(sys.argv[2])
    print(f"before  {a_meta['core']}, {a_meta['clock_hz'] / 1e6:.0f} MHz   {sys.argv[1]}")
    print(f"after   {b_meta['core']}, {b_meta['clock_hz'] / 1e6:.0f} MHz   {sys.argv[2]}")
    section = None
    for key, rb in b.items():
        ra = a.get(key)
        if ra is None:
            continue
        if key[0] != section:
            section = key[0]
            print(f"\n{section}")
        va, vb, unit = ra["value"], rb["value"], rb["unit"]
        change = (vb - va) / va * 100 if va else 0.0
        better = (change > 0) == (unit in HIGHER_IS_BETTER)
        verdict = "" if abs(change) < 2 else ("better" if better else "worse")
        print(f"  {key[1]:<44}{va:>11.2f}{vb:>11.2f}  {unit:<13}{change:>+7.1f}%  {verdict}")


if __name__ == "__main__":
    main()
