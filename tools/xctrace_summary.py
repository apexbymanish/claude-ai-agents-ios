#!/usr/bin/env python3
"""Summarize Instruments .trace files recorded with `xcrun xctrace record`.

xctrace's XML export deduplicates values (id="N" ... ref="N"), which makes raw
output unreadable for humans and LLMs. This script resolves refs and prints
compact, plain-text summaries.

Usage:
  xctrace_summary.py toc   <trace>                         # runs + available table schemas
  xctrace_summary.py table <trace> <schema> [--run N] [--limit N] [--grep TEXT]
  xctrace_summary.py top   <trace> [--run N] [--process NAME] [--main-thread]
                                   [--n 25] [--app-only BINARY]
  xctrace_summary.py hangs <trace> [--run N]               # potential-hangs + hang-risks

`top` reports where CPU time went (Time Profiler / CPU Profiler traces):
  self  = samples whose leaf frame is this function
  total = samples where this function appears anywhere in the stack
"""
import argparse
import subprocess
import sys
import xml.etree.ElementTree as ET
from collections import Counter


def run_export(trace, xpath=None, toc=False):
    cmd = ["xcrun", "xctrace", "export", "--input", trace]
    cmd += ["--toc"] if toc else ["--xpath", xpath]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        sys.exit(f"xctrace export failed: {res.stderr.strip() or res.stdout.strip()}")
    return ET.fromstring(res.stdout)


def table_xpath(run, schema):
    return f'/trace-toc/run[@number="{run}"]/data/table[@schema="{schema}"]'


class Resolver:
    """Resolves xctrace's id/ref deduplication across one exported document."""

    def __init__(self, root):
        self.by_id = {}
        for el in root.iter():
            i = el.get("id")
            if i is not None:
                self.by_id[i] = el

    def get(self, el):
        r = el.get("ref")
        return self.by_id.get(r, el) if r is not None else el

    def text(self, el):
        el = self.get(el)
        if el.tag == "sentinel":
            return ""
        return el.get("fmt") or (el.text or "").strip() or el.get("name", "")


def cmd_toc(a):
    root = run_export(a.trace, toc=True)
    for run in root.findall("run"):
        info = run.find("info")
        target = info.find("target") if info is not None else None
        proc = target.find("process") if target is not None else None
        summary = info.find("summary") if info is not None else None
        print(f"run {run.get('number')}:")
        if proc is not None:
            print(f"  process: {proc.get('name')} pid={proc.get('pid')}")
        if summary is not None:
            for k in ("duration", "template-name", "end-reason"):
                v = summary.find(k)
                if v is not None and v.text:
                    print(f"  {k}: {v.text.strip()}")
        schemas = sorted({t.get("schema") for t in run.iter("table") if t.get("schema")})
        print("  tables: " + ", ".join(schemas))


def load_table(a, schema):
    root = run_export(a.trace, xpath=table_xpath(a.run, schema))
    res = Resolver(root)
    node = root.find("node")
    if node is None:
        return res, [], []
    cols = [c.findtext("name") or c.findtext("mnemonic") for c in node.iter("col")]
    rows = node.findall("row")
    return res, cols, rows


def cmd_table(a):
    res, cols, rows = load_table(a, a.schema)
    if not cols:
        sys.exit(f"table '{a.schema}' not found in run {a.run} (try `toc`)")
    print("\t".join(cols))
    shown = 0
    for row in rows:
        vals = [res.text(c).replace("\n", " ") for c in row]
        line = "\t".join(vals)
        if a.grep and a.grep.lower() not in line.lower():
            continue
        print(line)
        shown += 1
        if a.limit and shown >= a.limit:
            break
    print(f"# {shown} of {len(rows)} rows", file=sys.stderr)


def cmd_top(a):
    schema = None
    toc = run_export(a.trace, toc=True)
    run_el = toc.find(f"run[@number='{a.run}']")
    available = {t.get("schema") for t in run_el.iter("table")} if run_el is not None else set()
    for s in ("time-profile", "cpu-profile", "time-sample"):
        if s in available:
            schema = s
            break
    if schema is None:
        sys.exit("no CPU sampling table found; record with 'Time Profiler' or 'CPU Profiler'")

    res, cols, rows = load_table(a, schema)
    self_w, total_w, binaries = Counter(), Counter(), {}
    total, matched = 0, 0
    for row in rows:
        thread = proc = bt = None
        weight = 1
        for c in row:
            c = res.get(c)
            if c.tag == "thread":
                thread = res.text(c)
            elif c.tag == "process":
                proc = res.text(c)
            elif c.tag in ("weight", "cycle-weight", "pmc-events"):
                try:
                    weight = int((c.text or "1").strip())
                except ValueError:
                    pass
            elif c.tag in ("tagged-backtrace", "backtrace"):
                bt = c
        total += weight
        if a.process and (proc is None or a.process.lower() not in proc.lower()):
            continue
        if a.main_thread and (thread is None or "Main Thread" not in thread):
            continue
        if bt is None:
            continue
        frames = []
        for f in bt.iter("frame"):
            f = res.get(f)
            name = f.get("name") or f.get("addr") or "?"
            b = f.find("binary")
            bname = res.get(b).get("name") if b is not None else "?"
            frames.append((name, bname))
        if a.app_only:
            # Keep only frames from the app binary; samples with none are dropped (not
            # attributed to a system leaf). Substring match so "My App" also matches
            # the Debug build's "My App.debug.dylib".
            frames = [fr for fr in frames if a.app_only.lower() in fr[1].lower()]
        if not frames:
            continue
        matched += weight
        self_w[frames[0][0]] += weight
        binaries.setdefault(frames[0][0], frames[0][1])
        for name in {fr[0] for fr in frames}:
            total_w[name] += weight
        for fr in frames:
            binaries.setdefault(fr[0], fr[1])

    unit = "ms" if schema == "time-profile" else "units"
    scale = 1_000_000 if schema == "time-profile" else 1
    print(f"schema={schema}  matched={matched/scale:.0f}{unit} of {total/scale:.0f}{unit} sampled")
    for title, counter in (("TOP SELF (leaf)", self_w), ("TOP TOTAL (inclusive)", total_w)):
        print(f"\n{title}")
        print(f"{'%':>6} {unit:>8}  binary :: function")
        for name, w in counter.most_common(a.n):
            pct = 100 * w / matched if matched else 0
            print(f"{pct:6.1f} {w/scale:8.0f}  {binaries.get(name, '?')} :: {name[:160]}")


def cmd_hangs(a):
    for schema in ("potential-hangs", "hang-risks"):
        res, cols, rows = load_table(a, schema)
        print(f"== {schema}: {len(rows)} rows")
        if cols and rows:
            print("\t".join(cols))
            for row in rows:
                print("\t".join(res.text(c) for c in row))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)

    t = sub.add_parser("toc"); t.add_argument("trace")
    t = sub.add_parser("table"); t.add_argument("trace"); t.add_argument("schema")
    t.add_argument("--run", type=int, default=1); t.add_argument("--limit", type=int, default=200)
    t.add_argument("--grep")
    t = sub.add_parser("top"); t.add_argument("trace")
    t.add_argument("--run", type=int, default=1); t.add_argument("--process")
    t.add_argument("--main-thread", action="store_true"); t.add_argument("--n", type=int, default=25)
    t.add_argument("--app-only", help="binary name (substring, case-insensitive), e.g. 'HomeFeature' or 'My App'; "
                                      "keeps only that binary's frames and drops samples without any")
    t = sub.add_parser("hangs"); t.add_argument("trace"); t.add_argument("--run", type=int, default=1)

    a = p.parse_args()
    {"toc": cmd_toc, "table": cmd_table, "top": cmd_top, "hangs": cmd_hangs}[a.cmd](a)


if __name__ == "__main__":
    main()
