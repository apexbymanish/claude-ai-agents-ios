#!/bin/bash
# vc_hierarchy.sh — snapshot the live UIKit screen hierarchy of an app on an iOS Simulator.
#
#   vc_hierarchy.sh <sim-udid> "<Executable Name>" [outfile]
#
# Attaches lldb (~20 s total, the app is paused meanwhile), prints, then DETACHES (app keeps running):
#   1. WINDOWS      every window: key?, hidden, userInteraction, level, alpha, root VC class
#   2. TOP CHAIN    root → presented → presented …: class, PARENT (presentingViewController),
#                   style, being presented/dismissed, view in window?, view interaction/alpha,
#                   nav stack depth + classes for navigation controllers
#   3. HIT TEST     which view/window/VC would receive a touch at 5 points (centre + 4 quadrants)
#                   — a blocker shows as a touch landing in an unexpected window/VC
#   4. INTERACTION  UIApplication.isIgnoringInteractionEvents (app-wide touch block)
#   5. HIERARCHY    UIKit's own +[UIViewController _printHierarchy] (children, nav stacks, states)
#
# Use between gestures, not during them. Dead-screen signals to look for:
#   - top VC view not in a window, alpha 0, or userInteraction NO
#   - a non-key / higher-level window with interaction YES covering the screen (invisible blocker)
#   - isIgnoringInteractionEvents = 1
#   - "isBeingPresented/Dismissed = 1" still true seconds after a gesture (stuck transition)
#   - a presented VC whose PARENT is not on screen (orphan), or the same class twice in a nav stack
set -u
udid=${1:?udid}; exe=${2:?executable name}; out=${3:-/dev/stdout}
# set DEVELOPER_DIR yourself if xcode-select points at the Command Line Tools

pid=$(ps -axo pid=,command= | grep -F "Devices/$udid/" | grep -F "$exe.app/$exe" | grep -v grep | awk '{print $1}' | head -1)
[ -z "$pid" ] && { echo "app '$exe' not running on $udid" >&2; exit 2; }

cmds=$(mktemp -t vchier)
cat > "$cmds" <<'LLDB'
process handle SIGSTOP -s false -p false -n false
thread select 1
expr -l objc -- @import UIKit
script print("===== WINDOWS =====")
expr -l objc -O -- (id)({ NSMutableString *s = [NSMutableString string]; for (UIScene *sc in [[UIApplication sharedApplication] connectedScenes]) { if (![sc isKindOfClass:[UIWindowScene class]]) continue; for (UIWindow *w in [(UIWindowScene *)sc windows]) { [s appendFormat:@"%@  key=%d hidden=%d interaction=%d level=%.0f alpha=%.2f frame=%@ root=%@\n", NSStringFromClass([w class]), (int)[w isKeyWindow], (int)[w isHidden], (int)[w isUserInteractionEnabled], (double)[w windowLevel], (double)[w alpha], NSStringFromCGRect([w frame]), NSStringFromClass([[w rootViewController] class])]; } } s; })
script print("===== TOP CHAIN (root -> presented) =====")
expr -l objc -O -- (id)({ NSMutableString *vh_s = [NSMutableString string]; UIWindow *vh_kw = nil; for (UIScene *vh_sc in [[UIApplication sharedApplication] connectedScenes]) { if (![vh_sc isKindOfClass:[UIWindowScene class]]) continue; for (UIWindow *vh_w in [(UIWindowScene *)vh_sc windows]) { if ([vh_w isKeyWindow]) vh_kw = vh_w; } } UIViewController *vh_vc = [vh_kw rootViewController]; int vh_d = 0; while (vh_vc != nil && vh_d < 12) { UIView *vh_v = [vh_vc isViewLoaded] ? [vh_vc view] : nil; [vh_s appendFormat:@"[%d] %@  parent=%@  style=%ld  presenting=%d dismissing=%d  inWindow=%d  viewInteraction=%d alpha=%.2f\n", vh_d, NSStringFromClass([vh_vc class]), NSStringFromClass([[vh_vc presentingViewController] class]), (long)[vh_vc modalPresentationStyle], (int)[vh_vc isBeingPresented], (int)[vh_vc isBeingDismissed], (int)([vh_v window] != nil), (int)[vh_v isUserInteractionEnabled], (double)[vh_v alpha]]; UIViewController *vh_k = vh_vc; if ([vh_vc isKindOfClass:[UITabBarController class]]) vh_k = [(UITabBarController *)vh_vc selectedViewController]; if (vh_k != nil && [vh_k isKindOfClass:[UINavigationController class]]) { UINavigationController *vh_nc = (UINavigationController *)vh_k; NSMutableArray *vh_nm = [NSMutableArray array]; for (UIViewController *vh_c in [vh_nc viewControllers]) { [vh_nm addObject:NSStringFromClass([vh_c class])]; } [vh_s appendFormat:@"      nav(%@) depth=%lu: %@  transitioning=%d\n", NSStringFromClass([vh_nc class]), (unsigned long)[[vh_nc viewControllers] count], [vh_nm componentsJoinedByString:@" > "], (int)([vh_nc transitionCoordinator] != nil)]; } vh_vc = [vh_vc presentedViewController]; vh_d++; } vh_s; })
script print("===== HIT TEST (who gets a touch at x,y) =====")
expr -l objc -O -- (id)({ NSMutableString *ht_s = [NSMutableString string]; NSMutableArray *ht_ws = [NSMutableArray array]; for (UIScene *ht_sc in [[UIApplication sharedApplication] connectedScenes]) { if (![ht_sc isKindOfClass:[UIWindowScene class]]) continue; [ht_ws addObjectsFromArray:[(UIWindowScene *)ht_sc windows]]; } [ht_ws sortUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) { return [@([b windowLevel]) compare:@([a windowLevel])]; }]; CGFloat ht_xs[5] = {201, 100, 300, 100, 300}; CGFloat ht_ys[5] = {437, 200, 200, 650, 650}; for (int ht_i = 0; ht_i < 5; ht_i++) { CGPoint ht_p = CGPointMake(ht_xs[ht_i], ht_ys[ht_i]); UIView *ht_hit = nil; UIWindow *ht_win = nil; for (UIWindow *ht_w in ht_ws) { if ([ht_w isHidden] || ![ht_w isUserInteractionEnabled] || [ht_w alpha] < 0.01) continue; UIView *ht_v = [ht_w hitTest:[ht_w convertPoint:ht_p fromCoordinateSpace:[[ht_w screen] coordinateSpace]] withEvent:nil]; if (ht_v != nil) { ht_hit = ht_v; ht_win = ht_w; break; } } UIResponder *ht_r = ht_hit; while (ht_r != nil && ![ht_r isKindOfClass:[UIViewController class]]) { ht_r = [ht_r nextResponder]; } [ht_s appendFormat:@"(%.0f,%.0f) -> %@ in %@ owned by %@\n", ht_p.x, ht_p.y, NSStringFromClass([ht_hit class]), NSStringFromClass([ht_win class]), NSStringFromClass([ht_r class])]; } ht_s; })
script print("===== INTERACTION =====")
expr -l objc -O -- (id)[NSString stringWithFormat:@"isIgnoringInteractionEvents=%d", (int)[[UIApplication sharedApplication] isIgnoringInteractionEvents]]
script print("===== UIKIT _printHierarchy =====")
expr -l objc -O -- (id)[UIViewController _printHierarchy]
process detach
LLDB

{
  echo "# vc_hierarchy $(date '+%F %T') udid=$udid exe=$exe pid=$pid"
  xcrun lldb --batch -p "$pid" -s "$cmds" -k "process detach" 2>&1 \
    | grep -v -E '^Executing commands|^NAME +PASS|^=====+ +=====|^SIGSTOP +false|^\(lldb\) |^Process [0-9]+ (stopped|detached|resuming)|^\* thread|^ +frame #|^->|^libsystem|^Target 0|^Executable binary|^Architecture set|^warning: \(arm64\)|^    0x|^ +[0-9]+ \t|^$' \
    | sed -e 's/^(lldb)//'
} > "$out"
rm -f "$cmds"
# confirm the app is still alive (detached cleanly)
ps -p "$pid" >/dev/null && echo "# app still running (pid $pid)" >> "$out" || echo "# WARNING: app pid $pid no longer running" >> "$out"
