#!/usr/bin/env python3
"""Diff two `heap` snapshots to find classes whose instance count/bytes grew.

Typical "abandoned memory" workflow (screen opened and closed N times):
  heap <pid|memgraph> --sortBySize > before.txt
  ... push/pop the screen N times ...
  heap <pid|memgraph> --sortBySize > after.txt
  heap_diff.py before.txt after.txt [--n 30] [--grep MyApp] [--min-count 1]

A class that grows by ~N (or a multiple of N) after N repetitions is a strong
leak/abandoned-memory candidate — e.g. a view controller or view model that
should have been deallocated on pop.
"""
import argparse
import re
import sys

# COUNT BYTES AVG CLASS_NAME [TYPE BINARY]. TYPE is one of a fixed set; BINARY may contain
# spaces ("My App.debug.dylib"); rows like "non-object" have neither TYPE nor BINARY.
ROW = re.compile(r"^\s*(\d+)\s+(\d+)\s+([\d.]+)\s+(.+?)(?:\s{2,}(ObjC|Swift|C\+\+|C|CFType)\s+(.+?))?\s*$")


def parse(path):
    stats, in_table = {}, False
    with open(path, errors="replace") as fh:
        for line in fh:
            if line.strip().startswith("COUNT") and "CLASS_NAME" in line:
                in_table = True
                continue
            if not in_table or line.strip().startswith("="):
                continue
            m = ROW.match(line)
            if not m:
                continue
            count, size, _avg, cls, _typ, binary = m.groups()
            key = (cls.strip(), binary or "")
            c, b = stats.get(key, (0, 0))
            stats[key] = (c + int(count), b + int(size))
    if not stats:
        sys.exit(f"no class table found in {path}; produce it with `heap <pid> --sortBySize`")
    return stats


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("before"); p.add_argument("after")
    p.add_argument("--n", type=int, default=30)
    p.add_argument("--grep", help="only classes/binaries containing this text")
    p.add_argument("--min-count", type=int, default=1, help="minimum instance-count growth")
    a = p.parse_args()

    before, after = parse(a.before), parse(a.after)
    rows = []
    for key in set(before) | set(after):
        bc, bb = before.get(key, (0, 0))
        ac, ab = after.get(key, (0, 0))
        dc, db = ac - bc, ab - bb
        if dc < a.min_count:
            continue
        if a.grep and a.grep.lower() not in f"{key[0]} {key[1]}".lower():
            continue
        rows.append((db, dc, bc, ac, key))
    rows.sort(key=lambda r: (r[0], r[1]), reverse=True)

    tb = sum(b for _, b in before.values()); ta = sum(b for _, b in after.values())
    print(f"heap total: {tb/1024:.0f} KB -> {ta/1024:.0f} KB ({(ta-tb)/1024:+.0f} KB)")
    print(f"{'+count':>8} {'+KB':>9} {'before':>8} {'after':>8}  binary :: class")
    for db, dc, bc, ac, (cls, binary) in rows[: a.n]:
        print(f"{dc:+8d} {db/1024:+9.1f} {bc:8d} {ac:8d}  {binary} :: {cls[:120]}")


if __name__ == "__main__":
    main()
