# Runtime agents — design (2026-12-08)

Adds three agents that **drive the app on the iOS Simulator** instead of only
reading code, plus the `tools/` helpers they call:

- `ios-instruments-profiler` — Instruments via `xcrun xctrace`, memory via
  `leaks`/`heap`/`footprint`/`malloc_history`.
- `ios-gesture-stress-tester` — abnormal touch input (Maestro first, then AXe).
- `ios-behavior-parity-auditor` — what silently disappears when a screen is
  replaced.

## Problem

The existing agents top out at `STATIC_ANALYSIS` unless a human runs the app.
In a real screen-rewrite project (legacy UIKit/VIPER Home → SwiftUI/TCA Home,
several stacked merge requests) the bugs that mattered were all invisible to
diff review and unit tests:

1. **Behavior that stopped running.** The old Home turned a side-menu
   library's edge-swipe off in `viewWillDisappear`; the new Home never did and
   the library default was on → a retired drawer opened on every screen. The
   same old screen was also the only reader of a QR-share-link value, several
   deep-link routes, a home-screen quick action and tab badges.
2. **Server-driven visibility lost.** The old Home listed only services the
   server returned; the new "services" sheet was hard-coded, so a service the
   server switched off was hidden in the Menu tab but still opened from Home.
3. **Abnormal input.** Two buttons tapped in the same instant presented two
   sheets; a pending-link flag was consumed by a screen that was about to be
   replaced.
4. **Lifecycle changes.** A popup chain moved from "every Home appear" to
   "once per login", so a push that rebuilt Home no longer re-showed a
   document re-request popup.

Each was eventually proven at runtime (Maestro flows, `simctl openurl`,
`simctl push`, a launch-argument response mock with one server menu code
removed, lldb breakpoint hit counts). The agents encode those procedures.

## Design decisions

**Evidence first.** Every finding carries a screenshot, a log line, a trace,
a heap/leaks number or a breakpoint hit count, plus `file:line` at a named git
ref, and is labelled `RUNTIME_VERIFIED` vs `STATIC_ANALYSIS` per
`ios-evidence-reporting`. "New in this PR" vs "legacy" is checked with
`git log -S`/`blame` before blaming anyone.

**Tools as small scripts, not MCP servers.** `xctrace export` XML is
deduplicated (`id`/`ref`) and unreadable for an LLM → `xctrace_summary.py`.
Abandoned memory isn't reported by `leaks` → `heap_diff.py` over snapshots
taken before/after N visits. What's on screen isn't the UIKit truth →
`vc_hierarchy.sh` (lldb attach → windows, root→presented chain with each
screen's parent, nav stacks, transition flags, hit test, `_printHierarchy`
→ detach). Gesture bugs announce themselves in the unified log →
`gesture_detect.sh`.

**Maestro first, AXe second.** Maestro is readable, repeatable and already
common; it is single-finger. AXe (simulator HID injection) adds edge-swipe
presets, raw touch down/up (a swipe-back released half-way), two-finger and
same-instant taps, pinch and rotate. Monkey testing is a seeded loop on AXe;
archived libraries (SwiftMonkey) were not used.

**Dead-screen definition.** A screen is "dead" if a probe tap on a safe
control changes nothing within 2 s, the hit test lands in a different
window/VC than the visible top screen (invisible blocker), its view is out of
the window / alpha≈0 / interaction off, or the app ignores interaction events.
A transition flag still set ≥2 s after a gesture is "stuck".

**Project facts live in `CLAUDE.md`, not in agents.** Bundle ID, Debug
server picker and which entries are production, login type, response-mock
hooks, debug network log, deep-link scheme, never-tap buttons, issue tracker.

## Safety (learned the hard way)

- Agents never type or guess credentials; a human logs in.
- A gesture-stress run once issued an un-anchored `axe gesture pinch` (AXe
  defaults to the screen centre) while a Debug server picker was showing; the
  finger lift selected the production row and the app made a few
  unauthenticated launch calls to production before the agent stopped. Rules
  since: on a server picker only one plain tap on the test server; every
  multi-touch gesture has explicit, UI-tree-checked coordinates; taps that
  dismiss system prompts are never repeated (they fall through to what's
  underneath); anything unsafe → terminate the app and report it first.
- Money-moving/destructive buttons are excluded; nothing is posted to the
  code host or tracker by the agents.

## Known limits

- Simulator timings are relative only; energy and Animation Hitches need a
  physical device.
- `vc_hierarchy.sh` pauses the app (~20 s per snapshot with `@import UIKit`),
  so it runs between gestures, not during them.
- Maestro stalls while lldb is attached with a Python breakpoint command; use
  auto-continue breakpoints and read per-location hit counts.
- Popups that depend on server state (e.g. a pending verification) can't be
  shown with an account that doesn't have it; prove the code path with
  breakpoint hit counts and say so.
