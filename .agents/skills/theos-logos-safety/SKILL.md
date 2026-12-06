---
name: theos-logos-safety
description: Safety and runtime hygiene rules for Theos, Logos (.x/.xm), and Objective-C method swizzling inside closed-source iOS apps like Spotify. Use when writing, auditing, or debugging tweak hooks, runtime inspection, or UIKit injection.
---

# Theos & Logos Runtime Safety

Apply these rules whenever adding or modifying `%hook`, `%subclass`, or Objective-C runtime code in an injected iOS tweak.

## 1. Never Blindly Call Private Selectors
- Verify class existence with `NSClassFromString(...)` / `%c(...)` before invoking private APIs.
- Guard every private selector with `[obj respondsToSelector:@selector(...)]` and confirm expected argument/return types from the target binary (`dsdump`/`otool`) or live FLEX inspection.
- Validate class membership with `isKindOfClass:` before accessing private properties or collection items from Spotify's queue/player objects.

## 2. Hook & `%orig` Discipline
- Always call `%orig` unless intentionally suppressing or replacing host behavior, and preserve the original return value and argument types.
- Keep hooked methods fast and re-entrancy safe; never block Spotify's playback or audio render threads with synchronous I/O, heavy graph searches, or UI work.
- Dispatch any UIKit updates (alerts, settings updates, Liquid Glass views) strictly to `dispatch_get_main_queue()`.

## 3. State Storage & Memory Safety
- Do not add raw ivars to hooked Spotify classes; use `objc_getAssociatedObject` / `objc_setAssociatedObject` with unique static `void *` keys (or dedicated helper singletons keyed by weak references).
- Avoid strong retain cycles with hooked player singletons, controllers, blocks, and `NSNotificationCenter` observers—capture `__weak typeof(self) weakSelf = self;` in blocks and clean up observers/timers on teardown.
- Bound any metadata or transition caches (e.g., `NSCache` or capped LRU dictionary) so long listening sessions do not trigger Jetsam memory kills.

## 4. Lifecycle & Version Resilience
- Assume Spotify player instances can be torn down and recreated across cold starts, background/foreground transitions, and Spotify Connect / Bluetooth handoffs—re-bind player bridges via lifecycle notifications or lazy re-attachment rather than caching one pointer forever.
- Gate iOS 26+ APIs (such as `UIGlassEffect`) with `@available(iOS 26, *)` and runtime class checks (`NSClassFromString(@"UIGlassEffect")`) so older iOS versions fall back cleanly without crashing.