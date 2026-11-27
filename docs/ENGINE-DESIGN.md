# `vcu` Engine Design: Semantic, Multi-Agent, 24h Background Computer Use

> **Status:** Architecture & Validation Design (Branch `design/engine`)  
> **Scope:** macOS 15+ primary backend (`vcu-macos`, validated against macOS 26 / Darwin 25.6 constraints), cross-platform core contract for a future Windows 11 backend (`vcu-win11`), driven by Claude, Codex, and Gemini via MCP.  
> **Clean-Room Policy:** Built strictly on public OS APIs, published research, and open-source prior art. No proprietary code inspected or copied.

---

## 1. One-Page Executive Summary

### The Thesis
Pure screenshot-and-click computer-use agents (capture full screen → send image to VLM → predict `(x, y)` → warp the physical mouse → guess whether it worked) are structurally mismatched to a **24h personal Mac shared by a human and multiple concurrent AI agents**. Literature (OSWorld, OSWorld-G, UI-TARS, GroundCUA) and our own hardware measurements (`docs/FINDINGS-2026-11-28.md`) expose five fatal flaws of pixel-only loops: (1) they steal the user's single physical pointer and focus; (2) Retina downscaling and dynamic layouts cause spatial click errors; (3) ScreenCaptureKit fails with `-3811` during display sleep and requires monthly TCC re-approval on macOS 15+; (4) blind actions fail silently (e.g., Antigravity's rich editor accepts `AXValue` with `.success` while ignoring it, and drops `CGEventPostToPid` `Delete`); and (5) full AX tree dumps hit 10 s timeouts while walk indices drift (`476` vs `618` nodes a minute apart).

**`vcu` replaces screenshot-and-click with a Semantic, Event-Driven, Verified, Multi-Driver Engine** running as one resident per-user `launchd` daemon (`vcud`) in `gui/<uid>`, exposed to Claude, Codex, and Gemini through thin, zero-permission stdio MCP bridges (`vcu-mcp`) over a UID-authenticated Unix domain socket.

### Core Architectural Pillars
1. **Single TCC-Stable Daemon (`vcud`) + Zero-Permission MCP Bridges (`vcu-mcp`):** Only `vcud` holds the self-signed `"vcu Local Signing"` identity and TCC grants (`Accessibility`, `Screen Recording`, `Post Events`). Any MCP client connects over `~/Library/Application Support/vcu/vcu.sock` (`0600`, peer UID verified via `LOCAL_PEERCRED`).
2. **Pluggable Multi-Driver Stack per Target Window:** Every leased target negotiates its highest-fidelity driver dynamically:
   - *Tier 1 — Structured App Adapter* (opt-in Chrome CDP for YouTube Studio/web apps; Adobe UXP bridge for Premiere; AppleScript where appropriate): immune to display sleep, tab-isolated, zero focus stealing.
   - *Tier 2 — Semantic OS Accessibility* (`AXUIElement` on macOS / `IUIAutomation` on Windows 11): zero-pointer, background-capable, accelerated via batched `AXUIElementCopyMultipleAttributeValues` and Chromium's native `AXUIElementsForSearchPredicate`.
   - *Tier 3 — Hybrid Vision + Window-Scoped Virtual Pointer* (`ScreenCaptureKit`/`WGC` + Apple Vision OCR + non-overlapping `CGEventPostToPid`/`PostMessage`): reserved for opaque canvases (Premiere timelines) or verified fallbacks.
3. **Stable Semantic Element Locators + Multi-Signal Fingerprints:** Replaces brittle walk indices with Playwright-style declarative locators (`role`, `name`, `domId`, `within` landmark, `nth`) backed by live pinned `AXUIElement` caches and structural fingerprints.
4. **Event-Driven Shadow Tree & Compact Diffs:** `AXObserver` (`CFRunLoop`) updates an in-memory per-window semantic graph and streams compact revision diffs (`+added / ~changed / -removed`) to agents instead of re-dumping 800-node trees every turn.
5. **Mandatory Act-Then-Verify Loop & Tiered Rich-Text Editing:** Every action captures pre-state, executes the least-invasive tier (`AXSelectedTextRange` + `AXSelectedText` → `AXMenuBar` Edit actions → `AXValue` → paced `CGEventPostToPid` with explicit `CGEventFlags`), and reads back post-state automatically—escalating or failing loudly rather than returning false `"ok"`.
6. **Security-Preserving 24h GUI Availability (No Unlocking):** Separates *display power sleep* from *session lock*. Combines four public-API strategies to be proven experimentally: (a) cached `AXWindow`/`AXWebArea` handle retention, (b) `IOPMAssertionDeclareUserActivity` wake pulses behind an intact lock screen, (c) leased `kIOPMAssertionTypePreventUserIdleDisplaySleep` during active jobs, and (d) an always-awake secondary/EDID dummy display for zero-light-up background rendering.
7. **Per-Agent Virtual Pointers, Virtual Displays, Semantic Skills & Defense-in-Depth Safety:** Each agent gets an isolated `vptr` and tiled workspace on an agent display, compiles repeated workflows into zero-token deterministic replay skills with single-step LLM self-healing, and is constrained by bundle-signed allow-lists, risk-tiered intent confirmations, secret-redacted hash-chained audit logs, human-always-wins yield, and a multi-channel instant kill switch.

### Phased Delivery & Validation First
- **Phase 0 (Experiments):** Run the ranked `vcu-probe` experiments via one-shot `launchd` plists (`KeepAlive=false`) to prove or kill our core OS hypotheses before writing daemon code.
- **Phase 1 (Core `vcud` + `vcu-mcp`):** Single-agent semantic engine (batched AX, locators, verified text edit/press, allow-list, audit, kill switch) across Antigravity, Chrome, and System Settings.
- **Phase 2 (Event-Driven Diffs & 24h Sleep Strategy):** `AXObserver` shadow tree, winning sleep/wake mechanism from E1/E6/E8, and opt-in Chrome CDP adapter.
- **Phase 3 (Multi-Agent Concurrency & Hybrid Vision):** Window leases, per-agent virtual pointers/displays, Premiere OCR/UXP hybrid driver, and record-and-replay skills.
- **Phase 4 (Windows 11 Backend):** `vcu-win11` implementing the identical core engine contract via UIA, WGC, and Named Pipes.

### Top 5 Experiments to Run First (Highest Value / Effort)
| Rank | ID | Experiment | Core Question Proved or Killed |
|---:|---|---|---|
| 1 | **E1** | Cached `AXWindow`/`AXWebArea` + `IOPMAssertionDeclareUserActivity` while locked | Does waking the display *without unlocking* or reusing cached AX handles restore `AXWebArea` and fix SCK `-3811`? |
| 2 | **E2** | Batched `AXUIElementCopyMultipleAttributeValues` + `AXUIElementsForSearchPredicate` | Can we cut Antigravity AX observation from ~10 s to <2 s (and targeted lookup to <50 ms)? |
| 3 | **E3** | Rich-Editor Mutation & Deletion Matrix with Read-Back | Which non-pointer-stealing method reliably inserts *and deletes* text in Antigravity's `AXTextArea`? |
| 4 | **E4** | `AXObserver` Event Fidelity & Shadow-Tree Diff Accuracy | Does Electron emit enough AX notifications to drive an incremental shadow tree without polling? |
| 5 | **E5** | Semantic Fingerprint Stability Across UI Drift & Restarts | Do multi-signal fingerprints eliminate unstable walk indices (`476` vs `618`) with ≥95% unique resolution? |

---

## 2. Measured Constraints & Prior Art Synthesis

### 2.1 Hard Constraints from Measured Facts (`docs/FINDINGS-2026-11-28.md`)
Every architectural decision below treats our measured macOS 26 / Darwin 25.6 observations as hard constraints:

| # | Measured Fact | Architectural Consequence |
|---|---|---|
| **C1** | TCC grants bind to code signature; `"vcu Local Signing"` (leaf designated requirement) survives rebuilds (verified over 6 rebuilds). Running under a host shell inherits the shell's responsible process and is denied; a `gui/<uid>` `launchd` job gets all 3 permissions (`true`). | Isolate all TCC-sensitive APIs inside one signed `launchd` agent (`vcud`). MCP bridges (`vcu-mcp`) run as thin unprivileged stdio processes under Claude/Codex/Gemini and talk to `vcud` over a local Unix socket. |
| **C2** | `launchctl submit` sets `KeepAlive=true`, causing unintended re-execution of actions. | All one-shot probe/test jobs must use `launchctl bootstrap gui/<uid>` with explicit `KeepAlive=false`; `vcud` itself is the only `KeepAlive=true` resident daemon, and every action carries an idempotency key. |
| **C3** | Electron (Antigravity) exposes web content to AX only after `AXManualAccessibility=true` on the app root (and Electron 28+ / renderer restarts can reset it). | `vcud` automatically enables and re-asserts `AXManualAccessibility=true` (and `AXEnhancedUserInterface=true`) on target attachment, window creation, and whenever `webAreas == 0`. |
| **C4** | Full AX walk (actions + settable attrs per node) takes ~10 s and truncates on Antigravity; light walk (role/title/desc/value) takes 0.2–1.4 s. Walk indices drift (`476` vs `618` nodes a minute apart). | Never expose raw walk indices as handles. Use batched IPC (`AXUIElementCopyMultipleAttributeValues`), Chromium in-process search (`AXUIElementsForSearchPredicate`), lazy attribute expansion, and stable semantic fingerprints. |
| **C5** | While the display sleeps (`CGSSessionScreenIsLocked=true` even when user does not consider Mac locked), `app.AXChildren`/`AXWindows` return only the menu bar (218 nodes, 0 windows/web areas), while `CGWindowListCopyWindowInfo` still lists bounds and ScreenCaptureKit fails (`-3811`). Returning to active restores 541–877 nodes immediately; another brokered product reads the full AX tree while asleep. | Treat display-sleep availability as a first-class subsystem: test cached AX references, display-wake assertions without unlock, secondary/dummy displays, and structured adapters (CDP) so observation never silently degrades to a menu bar. |
| **C6** | `AXPress` works (1.4 s on Antigravity); `AXValue` on Antigravity's rich `AXTextArea` returns `.success` but is ignored; `CGEventPostToPid` typing reaches background Electron, but posted `Delete` keys did not delete. | Never trust API return codes as proof of effect. Build mandatory act-then-verify read-back loops and a tiered text-editing pipeline (`AXSelectedTextRange`+`AXSelectedText`, `AXMenuBar` Edit actions, paced `CGEventPostToPid` with explicit flags). |
| **C7** | Synthetic input (`CGEventPostToPid`) is restricted to unlocked console sessions; semantic AX actions move no pointer and are allowed while locked. | Enforce strict session-state gating in `vcud`: expose live capability flags (`semantic`, `capture`, `syntheticInput`) per target so agents adapt gracefully instead of failing blindly. |

### 2.2 Prior Art & Public API Research Summary

1. **Apple Accessibility & HIServices (`ApplicationServices`):**
   - `AXUIElementCopyMultipleAttributeValues` collapses N serial Mach IPC round-trips per node into a single IPC call—the primary performance primitive used by high-throughput native AX tools.
   - `AXUIElementCopyParameterizedAttributeValue` with `AXUIElementsForSearchPredicate` (`AXSearchKey`, `AXSearchText`, `AXResultsLimit`, `AXVisibleOnly`) is natively implemented in both Chromium (`BrowserAccessibilityCocoa` → `OneShotAccessibilityTreeSearch`) and WebKit (`WebAccessibilityObjectWrapper`), pushing tree search into C++ inside the target process.
   - `AXObserver` registers per-PID callbacks on a `CFRunLoop` for structural and property changes (`AXFocusedUIElementChanged`, `AXValueChanged`, `AXTitleChanged`, `AXWindowCreated`, `AXUIElementDestroyed`, `AXLayoutChanged`, `AXLoadComplete`).
   - Display sleep vs. session lock: When the display powers down, WindowServer suspends graphical rendering layers and AppKit/HIServices often stops publishing windows under `app.AXChildren`/`AXWindows`; when explicitly locked, `loginwindow`/`SecurityAgent` isolates the foreground interactive desktop. Crucially, `AXUIElement` handles and background Chromium accessibility trees are subject to window occlusion (`NSWindow.occlusionState`) and renderer throttling unless kept materialized.

2. **Power Management (`IOKit.pwr_mgt`):**
   - `IOPMAssertionDeclareUserActivity(reason, kIOPMUserActiveLocal, &id)` wakes a sleeping display and resets idle timers, **without bypassing a security lock** (`CGSSessionScreenIsLocked` stays `true` if a password/TouchID lock is active).
   - `IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep, ...)` prevents idle display sleep for the lifetime of an assertion (automatically released if the process exits or releases it).

3. **Virtual & Headless Displays:**
   - **Public hardware path:** A physical HDMI/USB-C EDID dummy plug (or secondary display) provides a real `CGDirectDisplayID` with zero private APIs, survives all macOS upgrades, and keeps a GPU framebuffer active in headless or dimmed-builtin setups.
   - **DriverKit (`IOUserGraphics`):** Public SDK framework, but creating display extensions requires a heavily restricted Apple hardware-partner entitlement unavailable to general developers.
   - **`CGVirtualDisplay` (CoreGraphics):** Undocumented **private** Objective-C API used by open-source tools (DeskPad, BetterDisplay). Incompatible with Mac App Store distribution and vulnerable to OS updates. Therefore, `vcu` treats hardware/OS displays as the **strictly public default**, with `CGVirtualDisplay` isolated behind an optional, disabled-by-default local plugin trait if ever desired.

4. **ScreenCaptureKit Limits (macOS 15+):**
   - Error `-3811` (`SCStreamErrorFailedToStartCaptureStack`) occurs when WindowServer drops or reallocates display framebuffers during display sleep, or when targeting minimized/off-space windows without an active display lookup.
   - macOS 15 Sequoia+ enforces a **monthly recurring TCC re-authorization dialog** (`replayd` 30-day approval expiry) for programmatic ScreenCaptureKit usage outside the interactive system picker. This makes a screenshot-first architecture fundamentally fragile for 24h unattended Macs and strongly validates making **AX/structured drivers primary** and ScreenCaptureKit strictly on-demand.

5. **Chromium / Electron Accessibility & Multi-Process Input:**
   - Chromium builds its Blink `AXObject` tree lazily; `AXManualAccessibility=true` activates it, exposing `AXDOMIdentifier` (HTML `id`) and `AXDOMClassList` in addition to ARIA roles/names.
   - For `contenteditable` rich text editors (ProseMirror, Lexical, Monaco), Chromium often ignores direct `AXValue` writes, but routes `AXSelectedTextRange` + `AXSelectedText` (or `AXSelectedTextMarkerRange`) through Blink's native text-input pipeline.
   - `CGEventPostToPid(pid, event)` is strictly **process-scoped**, not window-scoped: CoreGraphics drops Cocoa `windowNumber` across processes. Keyboard events go to the app's internal key window; mouse events rely on global coordinates hitting a non-overlapping window bounds. Raw `kVK_Delete` without proper flags/window-key state can be dropped by `RenderWidgetHostViewCocoa` even when Unicode `insertText:` succeeds.

6. **App-Specific Realities (Premiere Pro & Web Apps):**
   - Adobe Premiere Pro draws custom C++/Metal panels whose internal timeline/effects controls are largely opaque to `AXUIElement` (only top-level windows, dialogs, and native menus are exposed). Adobe's modern **UXP** (`require('premierepro')`) provides an official structured API; for visual/UI gaps, single-window ScreenCaptureKit + on-device Vision OCR (`VNRecognizeTextRequest`) bridges the gap.
   - Chrome / YouTube Studio expose both rich AX trees and optional **Chrome DevTools Protocol (CDP)**, which operates completely independent of macOS display sleep, occlusion, and physical focus.

7. **Computer-Use Research & Open-Source Libraries:**
   - **OSWorld / OSWorld-G / UI-TARS / Anthropic & OpenAI CUA papers:** Show that pure-VLM screenshot agents fail systematically on (a) high-DPI downscaling loss on small controls, (b) dense repeating icon layouts, (c) dynamic UI state lag between screenshot and click, and (d) multi-window overlap. Hybrid grounding (structured semantics + visual fallback) drastically cuts error rates and token cost.
   - **Playwright Locators & ARIA Snapshots:** Demonstrate that role + accessible name + structural landmark scoping (`within`) + auto-waiting produce order-of-magnitude higher stability than coordinates or DOM/walk indices.
   - **browser-use, Hammerspoon (`hs.axuielement`), AXSwift:** Validate compact serialized AX representations for LLMs, event-driven AX observers, and Swift ergonomic wrappers over `AXUIElement`.

8. **Windows 11 Parity (`UIA` & `WGC`):**
   - **Windows UI Automation (UIA):** `IUIAutomationCacheRequest` mirrors `AXUIElementCopyMultipleAttributeValues`; Control Patterns (`InvokePattern`, `ValuePattern`, `TextPattern`, `TogglePattern`) operate cleanly on background/occluded windows without stealing the mouse.
   - **Windows Graphics Capture (WGC):** Captures individual `HWND`s directly from DWM even when fully occluded on an active desktop. However, like macOS, **locked or disconnected RDP sessions suspend DWM rendering**, requiring either an active console/virtual session or pure UIA/CDP adapters for unattended 24h runs.

---

## 3. System Architecture Overview

### 3.1 Process Topology & Trust Boundaries

`vcu` splits cleanly into an **unprivileged MCP edge** (one stdio bridge per AI client) and a **single TCC-privileged resident daemon (`vcud`)** inside the user's Aqua GUI login session (`gui/<uid>`):

```mermaid
flowchart LR
    subgraph Clients["AI Agent Clients (Unprivileged)"]
        C1["Claude (stdio)"] --> B1["vcu-mcp bridge"]
        C2["Codex (stdio)"] --> B2["vcu-mcp bridge"]
        C3["Gemini (stdio)"] --> B3["vcu-mcp bridge"]
    end

    B1 & B2 & B3 -->|"Unix Socket 0600 + LOCAL_PEERCRED"| IPC["IPC Router & Session Auth"]

    subgraph Daemon["vcud (launchd agent in gui/uid, signed 'vcu Local Signing')"]
        IPC --> Policy["Safety Policy Engine (Allow-List, Risk Tiers, Kill Switch)"]
        Policy --> Lease["Window Lease & Multi-Agent Scheduler (Per-PID Mailboxes)"]
        Lease --> Core["Engine Core (Locators, Shadow Tree, Verifier, Skill Runner)"]
        Core --> Power["Display/Session Guard (IOPM, Lock Monitor, Agent Display)"]
        Core --> Audit["Hash-Chained Audit Log (No Secrets/Pixels)"]
        Core --> Drivers["Pluggable Target Driver Stack"]
    end

    subgraph DriversGroup["Backend Drivers (macOS 15+ / future Win11)"]
        Drivers --> D1["Tier 1: App Adapters (Chrome CDP, Premiere UXP)"]
        Drivers --> D2["Tier 2: Semantic AX (Batched AXUIElement, AXObserver)"]
        Drivers --> D3["Tier 3: Hybrid Vision + vptr (SCK, Vision OCR, CGEventPostToPid)"]
    end

    D1 & D2 & D3 --> Apps["Target GUI Apps (Antigravity, Chrome, Premiere, System Settings)"]
```

### 3.2 Key Daemon Design Invariants
- **Single-Writer per Target, Multi-Agent Parallelism Across Targets:** Every target `PID` owns a Swift `actor` mailbox (`PidExecutor`). Agent A driving Antigravity and Agent B driving Chrome execute concurrently with zero lock contention. Two agents sharing one `PID` execute semantic reads concurrently and serialize mutations cleanly.
- **Typed, Generation-Stamped Target Handles:** Every handle binds `(backendId, bundleId, codeSignIdentity, pid, processStartTime, windowId, driverTier)`. Process restart or window close immediately invalidates the handle (`TargetExpired`), preventing stale actions from hitting recycled PIDs or wrong windows.
- **No Global Pointer Hijacking:** `.cgSessionEventTap` and `.cghidEventTap` are **disabled by default** and require an explicit, audited, user-approved `foreground_exclusive` lease (never used in background 24h mode).
- **Zero-TCC Bridges:** Claude, Codex, and Gemini never need Accessibility or Screen Recording permissions; they spawn `vcu-mcp`, which forwards JSON-RPC over `~/Library/Application Support/vcu/vcu.sock` (`0700` dir, `0600` socket). `vcud` verifies `peerUid == getuid()`.

### 3.3 MCP Server Tool Surface (Agent-Ergonomic & Token-Efficient)

Instead of low-level `screenshot` + `mouse_move(x, y)` + `click`, `vcu-mcp` exposes high-leverage semantic primitives:

| MCP Tool | Purpose | Key Parameters / Return |
|---|---|---|
| `vcu_status` | Live health, permissions, session/lock/display state, active leases, kill-switch status | Returns `capabilities` matrix per state (`semantic`, `capture`, `syntheticInput`, `tccExpiryDays`) |
| `vcu_list_targets` | Enumerate allow-listed running apps & windows with negotiated driver tiers | Returns `targetHandle`, `windowBounds`, `displayRole`, `driversAvailable`, `leasedBy` |
| `vcu_lease_target` | Acquire exclusive or shared window lease + optional placement on Agent Display | Returns `leaseId`, `vptr` state, initial `revision` |
| `vcu_observe` | Get compact semantic tree OR **diff since `sinceRevision`** (never raw 10s dumps) | Modes: `summary` (interactive landmarks/controls), `diff`, `subtree(locator)`, `ocr_region`, `screenshot_crop` |
| `vcu_find` | Resolve a Playwright-style `Locator` (with optional `waitMs` via `AXObserver`) | Returns `elementRef`, `fingerprint`, `confidence`, `state`, `bounds` (or `AmbiguousMatch` with candidates) |
| `vcu_act` | Execute verified action (`press`, `set_text`, `append_text`, `clear_text`, `select`, `focus`, `menu`, `scroll`, `vptr_click`, `key`) | Requires `intent` string + optional `expect` postcondition; returns `verified`, `before`, `after`, `tierUsed`, `diff` |
| `vcu_wait` | Wait via `AXObserver` (zero tight polling) for element state, text match, or tree settle | Params: `locator`, `condition`, `timeoutMs` |
| `vcu_skill_run` | Run a compiled deterministic semantic skill with parameters | Returns step-by-step verification trace; on step failure returns exact `failedStep` + local diff for single-step repair |
| `vcu_skill_record` | Start/stop recording (from agent trajectory or human demo) and compile into a skill | Outputs parameterized `.vcu-skill.json` with fingerprints & postconditions |

---

## 4. Deep Dive: Seven Core Architectural Inventions

Each subsystem below includes: (a) **Why it matters for our measured facts**, (b) **How to build it with public APIs**, (c) **Risks**, and (d) **A concrete `vcu-probe` + `launchd` experiment to prove or kill it**.

---

### 4.1 Semantic Element Locators & Stable Fingerprints (with Batched AX & In-Process Search)

#### Design
Walk indices (`press PID 412`) are fundamentally broken on live Electron/web apps. `vcu` introduces a two-part addressing model:
1. **Declarative Locator Query (Playwright-style):**
   ```json
   {
     "role": "AXButton",
     "name": { "contains": "New Conversation" },
     "domId": null,
     "within": { "role": "AXGroup", "name": { "contains": "Sidebar" } },
     "state": { "enabled": true },
     "nth": 0
   }
   ```
2. **Multi-Signal Element Fingerprint (persisted for re-resolution & skills):**
   ```json
   {
     "role": "AXButton",
     "subrole": null,
     "axIdentifier": "new-chat-btn",
     "domId": "new-chat-btn",
     "domClasses": ["sidebar-action", "primary"],
     "name": "New Conversation",
     "landmarkPath": ["AXWindow:Antigravity", "AXWebArea", "AXNavigation:Conversations"],
     "siblingRoleIndex": 0,
     "relRect": { "x": 0.08, "y": 0.06, "w": 0.12, "h": 0.03 }
   }
   ```
3. **4-Tier Resolution Cascade (Fastest to Most General):**
   - **T1 — Pinned Live `AXUIElement` Cache (~0.3 ms):** Check the cached `AXUIElement` ref directly using one `AXUIElementCopyMultipleAttributeValues` call; if `role` + `name`/`domId` still match, act immediately with **zero tree walk**.
   - **T2 — In-Process Search Predicate (~5–30 ms on Chromium/Electron/WebKit):** Query `AXUIElementCopyParameterizedAttributeValue(webArea, "AXUIElementsForSearchPredicate", params)` with `AXSearchKey` + `AXSearchText` + `AXResultsLimit`. Chromium executes the search in C++ inside its own address space—1 IPC round-trip instead of 800.
   - **T3 — Scoped Batched Subtree Walk (~30–150 ms):** Walk from the nearest still-live `landmarkPath` ancestor using `AXUIElementCopyMultipleAttributeValues` fetching `[AXRole, AXSubrole, AXTitle, AXDescription, AXIdentifier, AXDOMIdentifier, AXValue, AXEnabled, AXFocused, AXPosition, AXSize, AXChildren]` in **1 IPC call per node**, skipping `AXActions` and `settable` enumeration unless explicitly requested.
   - **T4 — Full-Window Fuzzy Fingerprint Scoring:** Score candidate nodes by weighted signals (`domId/axIdentifier`: 0.40, `role+exactName`: 0.30, `landmarkPath`: 0.15, `siblingRoleIndex`: 0.08, `relRect` IoU: 0.07). Require score ≥ 0.75 AND margin ≥ 0.15 over runner-up; otherwise return `AmbiguousMatch` with top-3 candidates instead of clicking the wrong control.

#### Why It Matters for Our Measured Facts
- **C4:** Full walks took ~10 s and truncated because `Accessibility.swift` makes ~10+ separate Mach IPC calls per node (title, desc, value, action names, attribute names, plus `IsAttributeSettable` for *every* attribute!). Even light walks took 0.2–1.4 s and returned unstable indices (`476` vs `618` nodes a minute apart).
- Batching attributes + `AXUIElementsForSearchPredicate` + pinned refs cuts latency by **10x–50x** and eliminates index drift entirely.

#### How to Build It with Public APIs
- `AXUIElementCopyMultipleAttributeValues(_:_:_:_:)` with `AXCopyMultipleAttributeOptions(rawValue: 0)` (allow partial attribute presence without aborting the batch).
- `AXUIElementCopyParameterizedAttributeValue(_:_:_:_:)` with `"AXUIElementsForSearchPredicate"` and a `CFDictionary` containing `"AXSearchKey"`, `"AXSearchText"`, `"AXDirection": "AXDirectionNext"`, `"AXResultsLimit"`, `"AXVisibleOnly"`.
- Standard public attributes: `kAXRoleAttribute`, `kAXSubroleAttribute`, `kAXTitleAttribute`, `kAXDescriptionAttribute`, `kAXIdentifierAttribute`, `"AXDOMIdentifier"`, `"AXDOMClassList"`, `kAXPositionAttribute`, `kAXSizeAttribute`, `kAXEnabledAttribute`, `kAXFocusedAttribute`, `kAXChildrenAttribute`.
- **Public `CGWindowID` ↔ `AXWindow` Binding (no private `_AXUIElementGetWindow`):** Match `CGWindowBounds` against `AXPosition`+`AXSize` (within ±2 pt tolerance) combined with `AXTitle` and `AXSubrole == "AXStandardWindow"`; if multiple windows share identical bounds and title, report `windowMatch = "ambiguous"` and require user/agent disambiguation or tiling.

#### Risks
- Some Electron/custom widgets omit `AXIdentifier`/`AXDOMIdentifier` and localize or dynamically mutate `AXTitle` (e.g., `"Inbox (3)"` → `"Inbox (4)"`). *Mitigation:* normalize numeric badges/timestamps in fuzzy matching and prefer `AXDescription` + `landmarkPath` + `relRect`.
- `AXUIElementsForSearchPredicate` is supported by Chromium and WebKit, NOT by generic AppKit/SwiftUI windows (`System Settings`) or Premiere. *Mitigation:* capability-probe once per `AXWebArea` and cache support; fall through seamlessly to T3 batched walk.
- Pinned `AXUIElement` references can silently refer to recycled virtualized list rows (e.g., virtual scroll in Slack/Antigravity). *Mitigation:* T1 ALWAYS verifies `role` + `name`/`domId` before acting.

#### Concrete `vcu-probe` + `launchd` Experiments to Prove or Kill It
- **Experiment E2 (`bench-ax`):** Add `vcu-probe bench-ax <pid> <role> <label>` comparing (1) existing `tree()`, (2) single-IPC batched `AXUIElementCopyMultipleAttributeValues` walk, and (3) `AXUIElementsForSearchPredicate` on Antigravity and Chrome via one-shot `launchd` (`KeepAlive=false`).
  - *Prove:* Batched full walk < 2.0 s (≥5x speedup over 10 s); search predicate < 50 ms on Chromium `AXWebArea`.
  - *Kill:* If `AXUIElementsForSearchPredicate` returns `kAXErrorParameterizedAttributeUnsupported` or misses Shadow-DOM controls on Antigravity, drop T2 for Electron and optimize T3 batched walk + parallel per-window queues.
- **Experiment E5 (`fingerprint` / `resolve-fp`):** Record fingerprints for 10 controls across Antigravity, Chrome, and System Settings; mutate UI (scroll, toggle sidebar, create new chat, resize window, restart app) and re-resolve via `launchd`.
  - *Prove:* ≥95% unique exact resolution across UI drift, ≥85% across restart, **0** false-positive matches.
  - *Kill/Revise:* If false positives > 0%, tighten score/margin thresholds and add parent-sibling anchor features.

---

### 4.2 Event-Driven Observation & Compact Semantic Diffs (`AXObserver` Shadow Tree)

#### Design
Polling full accessibility trees burns CPU, stalls Electron's main thread, and floods LLM context windows with repetitive 50 KB dumps. Instead, `vcud` maintains a **Shadow Semantic Tree** per leased window:
- **Initial Hydration:** One batched walk populates an in-memory graph keyed by stable internal `nodeId` (bound to `AXUIElement` + `Fingerprint`) at `revision = 1`.
- **Event-Driven Updates:** A dedicated `AXObserver` attached to the `CFRunLoop` of `PidExecutor` listens to:
  - Window lifecycle: `kAXWindowCreatedNotification`, `kAXUIElementDestroyedNotification`, `kAXFocusedWindowChangedNotification`, `kAXMainWindowChangedNotification`, `kAXWindowMovedNotification`, `kAXWindowResizedNotification`.
  - Content/interaction: `kAXFocusedUIElementChangedNotification`, `kAXValueChangedNotification`, `kAXTitleChangedNotification`, `kAXSelectedChildrenChangedNotification`, `kAXRowCountChangedNotification`, `"AXLayoutChanged"`, `"AXLoadComplete"`.
- **Debounced Subtree Reconciliation:** Notifications mark only the affected `AXUIElement` (or its parent landmark) dirty. A 50 ms coalescing timer re-reads *only* dirty subtrees via batched `AXUIElementCopyMultipleAttributeValues`, bumps `revision += 1`, and appends a compact **Semantic Diff** to a ring buffer (last 64 revisions):
  ```text
  # diff rev 14 -> 15 (Antigravity: Main Window)
  ~ [ref:b7f2] AXTextArea "Message" value="Deploy status?" (len=14)
  + [ref:c91a] AXButton "Send" enabled=true (under AXGroup "Composer")
  - [ref:a104] AXStaticText "Thinking..."
  ```
- **Staleness Guard (Hybrid Safety Net):** Because some Chromium/Electron DOM mutations do not emit macOS AX notifications reliably, `vcud` triggers a lightweight background check on action boundaries or if `now - lastEvent > staleTTL` (e.g., 5 s during active lease).

#### Why It Matters for Our Measured Facts
- **C4:** Re-walking Antigravity takes 0.2–10 s every turn; diff-based observation drops per-turn observation latency to **<10 ms** (reading from RAM!) and cuts LLM prompt tokens by **5x–20x**.
- **C5:** Keeping an active `AXObserver` registered on both the app and `AXWebArea` also directly tests Hypothesis #5 from `docs/locked-ax.md` (whether an active observer keeps Chromium's AX bridge alive across idle/sleep transitions).

#### How to Build It with Public APIs
- `AXObserverCreate(pid, callback, &observer)` + `AXObserverAddNotification(observer, element, notification, refcon)`.
- Attach `AXObserverGetRunLoopSource(observer)` to a dedicated thread's `CFRunLoop` (or `@MainActor` run loop inside `vcud` configured with `NSApplication.shared.setActivationPolicy(.accessory)`).
- Maintain a `CFHash`-backed map (`[AXUIElement: NodeID]`) since `AXUIElement` conforms to `Hashable` / `CFEqual` in CoreFoundation.
- Coalesce bursts with `DispatchSourceTimer` / `CFRunLoopTimer` (50 ms debounce, 250 ms max-wait).

#### Risks
- **Notification Storm:** Streaming LLM tokens in Antigravity or rapid animations in Premiere can fire hundreds of `AXValueChanged`/`AXLayoutChanged` events per second, choking the observer run loop. *Mitigation:* 50 ms coalescing + per-element rate limit (max 4 subtree refreshes/sec per `AXWebArea`) + subscribe selectively to `AXWebArea`/window rather than noisy text descendants when idle.
- **Silent Missed Mutations:** Virtualized web frameworks (React/Canvas) sometimes mutate text without emitting `AXValueChanged` on macOS. *Mitigation:* hybrid reconciliation on `vcu_act` read-back and explicit `forceRefresh: true` escape hatch.

#### Concrete `vcu-probe` + `launchd` Experiment to Prove or Kill It
- **Experiment E4 (`diffprobe`):** Add `vcu-probe diffprobe <pid> <seconds> --accessory` that registers the full notification set on `app` AND `AXWebArea`, logs every notification with timestamp + element role, and at `t = 5, 10, 15, ...` compares the observer-maintained shadow tree against a fresh batched walk while 5 known UI mutations occur in Antigravity and Chrome.
  - *Prove:* ≥90% of mutations emit a notification within 250 ms; shadow tree matches ground truth on interactive elements; idle CPU < 2%.
  - *Kill/Revise:* If Electron emits <50% of DOM mutations (e.g., misses button enable/disable or streaming text completion), downgrade `AXObserver` to a wakeup/focus/window-lifecycle hint and rely on fast batched `AXUIElementCopyMultipleAttributeValues` on-demand diffs.

---

### 4.3 Act-Then-Verify Loops & Tiered Rich-Text Mutation

#### Design
In `vcu`, **no action is considered complete when the OS call returns**. Every `vcu_act` executes a 4-stage closed loop:
1. **Pre-Snapshot:** Capture targeted pre-state of the element and its immediate parent (`role`, `enabled`, `focused`, `value`, `numberOfCharacters`, `selectedTextRange`, `expanded`, `windowCount`, `revision`).
2. **Tiered Execution:** Execute the least-intrusive strategy supported for the action & target driver.
3. **Automatic Read-Back (Observer + Bounded Poll):** Wait up to `verifyTimeoutMs` (default 600 ms) for either an `AXObserver` confirmation event or a batched attribute read-back satisfying the **Postcondition**.
4. **Auto-Escalation or Loud Failure:** If Tier *k* returns `.success` from the OS API yet read-back shows **no effect**, `vcud` automatically escalates to Tier *k+1* (within policy permissions) and logs the fallback; if all permitted tiers fail verification, return `VerificationFailed { before, after, tiersTried }` so the AI agent never hallucinates progress.

#### Solving Rich-Text Input & Deletion (Antigravity / Electron / Web Editors)
For `set_text`, `append_text`, and `clear_text` on rich editors (`AXTextArea` / `contenteditable`), `vcud` uses a strict escalation ladder:
- **Tier 1 — Semantic AX Selection Replacement (Zero Pointer, Zero Focus Steal, Lock-Safe):**
  1. Focus target (`kAXFocusedAttribute = true`), verify `AXFocused == true`.
  2. Read `kAXNumberOfCharactersAttribute` (or parameterized `AXTextMarkerRangeForUIElement`).
  3. Set `kAXSelectedTextRangeAttribute` = `CFRange(0, count)` (for replace/clear) or `CFRange(count, 0)` (for append); fallback to `AXSelectedTextMarkerRange` if `CFRange` returns `kAXErrorIllegalArgument`.
  4. Set `kAXSelectedTextAttribute` = `newText` (or `""` to clear). Chromium routes `AXSelectedText` through Blink's `InputEvent` pipeline so ProseMirror/Lexical/React state stays synchronized!
- **Tier 2 — Native `AXValue` Write (Zero Pointer, Lock-Safe):**
  - `AXUIElementSetAttributeValue(el, kAXValueAttribute, text)` — fast and reliable on AppKit `NSTextField` and simple `<input>`.
- **Tier 3 — Semantic Menu Bar Edit Commands (Zero Pointer, Lock-Safe, Works Even When `CGEventPostToPid` Drops `Delete`):**
  - Focus target element, then `AXPress` the target app's own `AXMenuBar → Edit → Select All` followed by `Edit → Delete` (for clear) — directly invoking Cocoa's responder chain (`selectAll:`, `delete:`) without synthetic keycodes!
- **Tier 4 — Paced Background `CGEventPostToPid` (Unlocked Console Only, Never Moves Pointer):**
  - Focus element (`AXFocused = true`), verify focus, then post `CGEvent` down/up pairs with:
    - **Explicit `CGEventFlags`** (`[]` for plain keys, `.maskCommand` for `Cmd+A` using `kVK_ANSI_A`),
    - **Micro-pacing** (8–15 ms between down/up and between `Cmd+A` and `kVK_Delete`),
    - Testing both hardware `kVK_Delete` (`0x33`) with cleared `unicodeString` AND `unicodeString = "\u{7f}"` / `kVK_ForwardDelete` (`0x75`),
    - Never using `NSPasteboard` (clipboard) unless explicitly opted in, to avoid clobbering the user's clipboard!
- **Read-Back Verification:** Read `kAXValueAttribute`, `kAXNumberOfCharactersAttribute`, AND (critical for `contenteditable` divs whose `AXValue` is empty while children hold text!) concatenated child `AXStaticText` values.

#### Why It Matters for Our Measured Facts
- **C6:** Directly addresses two measured failures in `FINDINGS-2026-11-28.md`: (1) `AXValue` on Antigravity's `AXTextArea` returned `.success` but did nothing; (2) `CGEventPostToPid` `Delete` keys were posted (`deliveryVerified: false`) but did not delete.
- Reading `Sources/vcu-probe/Input.swift` revealed why: `type` sends `virtualKey: 0` + `keyboardSetUnicodeString` (which Chromium routes via `insertText:`), whereas `key("delete")` sends raw `kVK_Delete` with `.privateState`, zero delay between down/up, and no verification.

#### How to Build It with Public APIs
- `AXValueCreate(.cfRange, &cfRange)` + `AXUIElementSetAttributeValue(..., kAXSelectedTextRangeAttribute, ...)` + `kAXSelectedTextAttribute`.
- `AXUIElementCopyParameterizedAttributeValue(..., "AXTextMarkerRangeForUIElement", ...)` + `"AXSelectedTextMarkerRange"`.
- `kAXMenuBarAttribute` traversal + `AXUIElementPerformAction(menuItem, kAXPressAction)`.
- `CGEvent(keyboardEventSource:virtualKey:keyDown:)` with explicit `event.flags`, `keyboardSetUnicodeString`, and `postToPid(pid)`.

#### Risks
- Some web editors intercept `Edit → Delete` or do not wire `AXSelectedTextRange` to React state properly. *Mitigation:* Per-app learned tier preference cached in `vcud` (start with the highest tier that previously verified on that `(bundleId, role)`!).
- Auto-escalation could double-insert text if Tier 1 succeeded asynchronously *after* `verifyTimeoutMs`. *Mitigation:* Only escalate if pre-state == post-state *and* no `AXValueChanged` event arrived; use a 600 ms verification window with early exit on first confirmed match.

#### Concrete `vcu-probe` + `launchd` Experiment to Prove or Kill It
- **Experiment E3 (`editprobe`):** Add `vcu-probe editprobe <pid> <role> <label> <text>` that runs all 5 insert/delete strategies sequentially against Antigravity's message box (background, unlocked) via `launchd`, performing automated read-back (`AXValue`, `AXNumberOfCharacters`, child `AXStaticText`) before and after each strategy and timing each.
  - *Prove:* At least one zero-pointer strategy achieves 100% verified insert **and** verified delete in <500 ms across 5 consecutive trials without stealing focus or pointer.
  - *Kill:* Eliminate any strategy that fails read-back on Antigravity from its default escalation ladder (recording exact behavior in the engine's app capability profile).

---

### 4.4 Keeping or Waking the GUI While Away Without Unlocking or Weakening Security

#### Design
Our most critical empirical puzzle (**C5**) is: *when the Mac's display sleeps due to idle, `AXWindows` disappears (only the 218-node menu bar remains) and `SCScreenshotManager` fails with `-3811`, even though another brokered product still reads the full AX tree.* Critically, **we must NEVER unlock the session, disable the login password, or weaken FileVault/lock-screen security.**

`vcu` models **Display Power State** and **Session Lock State** as two orthogonal axes:

| Display State | Lock State (`CGSSessionScreenIsLocked`) | Expected Capabilities (to be empirically verified) |
|---|---|---|
| Awake | Unlocked (`false`) | Full AX + SCK Capture + Background `CGEventPostToPid` + CDP |
| **Awake (or Secondary Display Active)** | **Locked (`true`)** | **Target 24h Safe State:** Password lock 100% intact; semantic AX + CDP (and possibly SCK) alive without weakening security! |
| Asleep (All Displays Off) | Locked (`true`) | Menu bar only via `app.AXWindows` (measured); CDP still works; test whether cached `AXWindow`/`AXWebArea` survives! |

To keep or wake the GUI available safely while the user is away, `vcu` layers **four strictly public-API mechanisms** (ordered from zero-light-up to on-demand display wake):

1. **Layer A — Structured App Adapters (Zero Display Dependency):** For Chrome/web apps (YouTube Studio), opt-in loopback CDP works identically whether the display is asleep, locked, or headless.
2. **Layer B — Persistent Cached `AXWindow`/`AXWebArea` Handles + `.accessory` Run Loop + `AXObserver`:** Hold concrete `AXWindow` and `AXWebArea` `AXUIElement` references acquired while awake inside resident `vcud` (running `NSApplication.shared` with `.accessory` policy and an active `RunLoop`), rather than re-traversing `app.AXWindows` on every call.
3. **Layer C — Always-Awake Secondary / EDID Dummy Display (Zero Physical Light-Up):** Plug a cheap 4K HDMI/USB-C EDID dummy plug (100% public hardware, no private APIs) and park agent-managed windows on that display. Even when the MacBook's built-in screen dims to 0 or sleeps (or lid closes on power adapter with "Prevent automatic sleeping when display is off"), WindowServer maintains an active framebuffer on the dummy display so windows stay unoccluded (`NSWindow.occlusionState` visible), keeping Chromium AX and ScreenCaptureKit alive with **zero light emitted in the room**.
4. **Layer D — Scoped, Auto-Expiring Display-Wake Pulse / Lease Behind the Lock Screen:** When no secondary display is present and an agent needs AX/capture while the display is asleep:
   - Pulse `IOPMAssertionDeclareUserActivity("vcu agent job", kIOPMUserActiveLocal, &id)` and/or acquire a short-lived `kIOPMAssertionTypePreventUserIdleDisplaySleep` lease (e.g., 30 s, auto-released immediately after the action completes).
   - **Security invariant:** On macOS, `IOPMAssertionDeclareUserActivity` wakes the display *to the lock screen*—it **cannot** unlock a locked session (`CGSSessionScreenIsLocked` remains `true`). `vcud` asserts `locked` state did not weaken, permits **only** semantic AX actions (`semantic: true`) while locked, and immediately releases the assertion so the display sleeps again.

#### Why It Matters for Our Measured Facts
- **C5 & C7:** Solves the single biggest blocker to 24h unattended operation on a real MacBook. Notice also the clue in `FINDINGS-2026-11-28.md`: *"the session reports `CGSSessionScreenIsLocked` true even when the user does not consider the Mac locked"* — macOS often turns off the display and sets `CGSSessionScreenIsLocked=true` on idle timeout; distinguishing idle display power-down from hard security lock and testing whether waking the display *while locked* restores `AXWindows` directly explains how background AX can work 24h!

#### How to Build It with Public APIs
- `IOKit.pwr_mgt`: `IOPMAssertionDeclareUserActivity`, `IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep, kIOPMAssertionLevelOn, reason, &assertionID)`, `IOPMAssertionRelease(assertionID)`.
- `AppKit`: `NSApplication.shared.setActivationPolicy(.accessory)`, `NSWorkspace.screensDidSleepNotification` / `screensDidWakeNotification`, `DistributedNotificationCenter` (`com.apple.screenIsLocked` / `com.apple.screenIsUnlocked`).
- `CoreGraphics`: `CGGetActiveDisplayList`, `CGDisplayIsAsleep`, `CGSessionCopyCurrentDictionary`.
- `ApplicationServices`: Long-lived `AXUIElement` cache + `AXObserver` attached to `CFRunLoop`.

#### Risks
- **Physical screen glow at night (Layer D):** Calling `IOPMAssertionDeclareUserActivity` wakes the built-in laptop panel to the lock screen for a few seconds. *Mitigation:* Prefer Layer A (CDP), Layer B (cached handles), and Layer C (EDID dummy plug + dimmed/closed built-in screen); make Layer D an opt-in policy (`allowDisplayWakeWhileLocked: bool`) with quiet-hours support.
- **OS policy change:** Future macOS releases could gate `AXWindow` reads even when the display is awake behind a lock screen. *Mitigation:* Capabilities are probed live at runtime (`vcu_status`); if locked AX is blocked, `vcud` fails closed and surfaces structured `SessionLocked` status rather than hanging.
- **Battery drain if assertion leaks:** *Mitigation:* Hard watchdog timer inside `vcud` caps any single `PreventUserIdleDisplaySleep` lease to 120 s max, and `IOPMAssertion`s are kernel-bound to `vcud`'s PID so a crash releases them automatically.

#### Concrete `vcu-probe` + `launchd` Experiments to Prove or Kill It
- **Experiment E1 (`sleepwake`):** Add `vcu-probe sleepwake <pid> <seconds> --accessory` that:
  1. While awake, captures concrete `AXWindow` and `AXWebArea` `AXUIElement` handles + registers `AXObserver`.
  2. Waits until `CGDisplayIsAsleep == true` (display sleeps).
  3. Tests **Phase A (Asleep):** queries (i) fresh `app.AXWindows`, (ii) the *cached* `AXWindow` handle, (iii) the *cached* `AXWebArea` handle, and (iv) `SCScreenshotManager.captureImage`.
  4. Tests **Phase B (Wake-Without-Unlock):** calls `IOPMAssertionDeclareUserActivity(..., kIOPMUserActiveLocal, ...)`, waits 1 s, records `CGSSessionScreenIsLocked` (verifying it stays `true`!), and re-runs (i)–(iv).
  - *Prove:* Either Phase A (cached handles) OR Phase B (display awake while locked) recovers ≥500 nodes / ≥1 `AXWebArea` (and optionally resolves SCK `-3811`) while `CGSSessionScreenIsLocked` remains `true`.
  - *Kill:* If both Phase A and Phase B still return 0 windows while locked, then macOS 26 gates `AXWindow` strictly on `CGSSessionScreenIsLocked` (not display power)—in which case E8 (dummy display) and E12 (CDP / `Virtualization.framework` guest) become the mandatory 24h paths.
- **Experiment E6 (`sleephold`):** Acquire `kIOPMAssertionTypePreventUserIdleDisplaySleep`, have the user explicitly press `Ctrl+Cmd+Q` to lock, wait 120 s, and log `lockstate` + `AXWindows` + `SCScreenshotManager` every 10 s; then release the assertion and verify normal display sleep resumes.
- **Experiment E8 (`dummy-display`):** With a 4K HDMI/USB-C dummy plug attached and an Antigravity window placed on it via `AXPosition`, let the primary display sleep (or close lid on power) and run `lockprobe` + `capture` via `launchd`.

---

### 4.5 Per-Agent Virtual Pointers, Per-Agent Virtual Displays & Multi-Driver App Adapters

#### Design
Supporting Claude, Codex, and Gemini simultaneously—without ever touching the human's cursor—requires decoupling **"where an agent points"** from **"where the hardware mouse is"**:

1. **Per-Agent Virtual Pointer (`vptr`):**
   - Each leased `(agentId, windowId)` gets an isolated virtual pointer state: `{ localX, localY, scale, lastHoverRef, lastClickTs }`.
   - Coordinates are always **window-local** (immune to window repositioning!) and translated through live `CGWindowBounds` only at dispatch time.
   - **80–90% of actions never need coordinates at all** (executed via Tier 1 App Adapters or Tier 2 Semantic AX).
   - When Tier 3 coordinate dispatch is required (e.g., Premiere timeline or canvas click), `vcud` dispatches `CGEventPostToPid(pid, event)` only after verifying:
     1. Session is unlocked (`C7`),
     2. Target window is non-overlapping with any other window of the *same PID* at `(globalX, globalY)` (preventing the `CGEventPostToPid` PID-vs-window routing bug!),
     3. The physical user mouse has been idle (or outside that window) for ≥1.5 s (Human-Always-Wins yield).

2. **Per-Agent Virtual Displays (Workspace Isolation):**
   - **Primary Public-API Implementation:** Dedicate a secondary monitor or $10 EDID dummy plug as the **Agent Canvas**. When an agent leases a window with `placement: "agent_display"`, `vcud` moves and tiles it non-overlapping on that display using public `kAXPositionAttribute` and `kAXSizeAttribute` (e.g., Agent 1 = left half, Agent 2 = right half).
   - **Visual Audit Overlay (Optional):** A click-through transparent `NSWindow` (`ignoresMouseEvents = true`, `level = .floating`) draws colored cursor halos (`Claude`, `Codex`, `Gemini`) at each `vptr`'s coordinates so the user can monitor agents visually without losing physical mouse control.
   - **Optional Non-Public / High-Isolation Extensions:**
     - *Local-only plugin (explicitly private, disabled by default):* `CGVirtualDisplay` can create software displays without a physical dongle on non-App-Store developer machines, behind a `DisplayProvider` protocol so core `vcud` contains zero private APIs.
     - *Full Multi-Cursor Unattended Sandbox (100% public Apple Silicon API):* For workflows requiring concurrent synthetic mouse/keyboard input while the host Mac is locked, `Virtualization.framework` (`VZMacOSVirtualMachine` + `VZMacGraphicsDeviceConfiguration`) runs isolated lightweight macOS guest workspaces—each with its own independent virtual display, unlocked console, and cursor!

3. **App-Class Multi-Driver Stack:**
   | Target App Class | Primary Driver | Secondary / Fallback | Multi-Agent Concurrency Model |
   |---|---|---|---|
   | **Chrome / Web Apps (YouTube Studio)** | Opt-in loopback **CDP** (`Accessibility`, `DOM`, `Input`) | Batched `AXUIElement` + `AXUIElementsForSearchPredicate` | True per-tab parallelism (N agents on N tabs, works asleep!) |
   | **Electron Apps (Antigravity)** | Batched `AXUIElement` + `AXObserver` + `AXSelectedText` | `AXMenuBar` + paced `CGEventPostToPid` | Parallel reads; per-PID serialized mutations |
   | **Native macOS (System Settings)** | Batched `AXUIElement` (`AXPress`, `AXValue`) | None needed (strictly safety-gated) | Serialized per app |
   | **Opaque Canvas (Premiere Pro)** | Opt-in **Adobe UXP** local bridge + `AXMenuBar` | `ScreenCaptureKit` single-window + Apple Vision `VNRecognizeTextRequest` OCR + `vptr` `CGEventPostToPid` | Dedicated window lease on Agent Display |

#### Why It Matters for Our Measured Facts
- **C4, C6, C7 & Workload:** The user runs Antigravity, Chrome, Premiere, System Settings, and YouTube Studio concurrently while working on the same Mac. A single strategy cannot cover all five: Premiere lacks deep AX; YouTube Studio is trivial and sleep-proof via CDP; Antigravity needs `AXManualAccessibility` + verified rich-text editing; and multiple agents hitting two Chrome/Antigravity windows with `CGEventPostToPid` would collide without spatial non-overlap + window leases!

#### How to Build It with Public APIs
- `kAXPositionAttribute` / `kAXSizeAttribute` (`AXValueCreate(.cgPoint / .cgSize)`) for non-overlapping tiling on a secondary/dummy display.
- `CGGetActiveDisplayList` + `CGDisplayBounds` to identify non-main Agent Displays.
- `Vision.framework`: `VNRecognizeTextRequest` (fast, on-device Neural Engine OCR with normalized bounding boxes in ~40–100 ms per window crop!).
- Standard WebSocket client (`URLSessionWebSocketTask`) to loopback-only Chrome DevTools Protocol (`127.0.0.1:<port>` with user opt-in profile).
- `Virtualization.framework` (optional Tier-4 full-isolation backend on Apple Silicon).

#### Risks
- **Same-PID Window Routing Ambiguity:** Even when two windows of the same Electron/Chrome PID do not overlap, some apps route `CGEventPostToPid` *keyboard* events only to the app's internal key window (`AXMainWindow`), ignoring background windows of the same PID. *Mitigation:* Never allow concurrent same-PID keyboard posting; verify with Experiment E7 and use CDP or semantic AX for same-PID multi-window work.
- **Premiere Custom Hit-Testing:** Background `CGEventPostToPid` mouse clicks on Premiere may be ignored if Premiere requires app activation to process timeline drags. *Mitigation:* Test in Experiment E11; where background clicks fail, prefer Adobe UXP bridge or explicit user-approved foreground burst.
- **ScreenCaptureKit 30-day TCC Expiry (macOS 15+):** Monthly re-prompt breaks unattended Tier-3 OCR capture if unnoticed. *Mitigation:* Track last successful capture + surface proactive expiry reminder in `vcu_status` and menu bar before day 30; keep Tier 1 & Tier 2 completely independent of Screen Recording TCC.

#### Concrete `vcu-probe` + `launchd` Experiments to Prove or Kill It
- **Experiment E7 (`multiprobe`):** Place two windows of Chrome (and two of Antigravity) side-by-side non-overlapping via `AXPosition`/`AXSize`. Send alternating background `CGEventPostToPid` clicks to window A and window B without activating the app, and verify via AX read-back whether each click landed in the intended window.
  - *Prove:* 100% of clicks route to the targeted window with zero bleed to the sibling window and zero physical cursor movement.
  - *Kill:* If macOS/Electron routes clicks only to `AXMainWindow` regardless of coordinates, disallow same-PID multi-window `vptr` clicks in `vcud` and enforce 1-active-window-per-PID for coordinate fallback.
- **Experiment E11 (`visionprobe`):** Capture a background Premiere Pro window via `SCScreenshotManager`, run Apple Vision `VNRecognizeTextRequest`, locate a panel/tab label, and test background `CGEventPostToPid` click + AX/OCR read-back.
- **Experiment E12 (`cdp-sleep`):** Run a `launchd` probe hitting Chrome's loopback CDP (`Accessibility.getFullAXTree` + DOM click/type on a test page / YouTube Studio) while the display is asleep and locked. Proves 100% sleep immunity for web workflows.

---

### 4.6 Record-and-Replay Semantic Skills (with Single-Step LLM Self-Healing)

#### Design
Repeated 24h workflows (e.g., "open Antigravity → start new conversation → submit daily brief", or "YouTube Studio → upload draft → fill metadata → save unlisted") should not pay 15 VLM/LLM round-trips and nondeterministic failure rates every run.

`vcu` introduces **Semantic Skills** (`.vcu-skill.json`):
1. **Recording:** Either (a) **Compile from Agent Trace** (automatically distill any successful `vcu_act` sequence into a parameterized skill) or (b) **Record Human Demo** (via `AXObserver` + listen-only `CGEventTap` capturing which semantic `AXUIElement` the human clicked/typed, immediately discarding raw `(x, y)` in favor of its `Fingerprint` and `Locator`).
2. **Skill Format:**
   ```json
   {
     "name": "antigravity.new_prompt",
     "targetBundle": "com.google.antigravity",
     "params": ["prompt_text"],
     "steps": [
       {
         "id": "new_chat",
         "intent": "Open a fresh conversation",
         "locator": { "role": "AXButton", "name": { "contains": "New Conversation" } },
         "fingerprint": { "role": "AXButton", "landmarkPath": ["AXWindow", "AXWebArea"] },
         "action": { "type": "press" },
         "expect": { "treeChanged": true, "timeoutMs": 2000 }
       },
       {
         "id": "enter_prompt",
         "intent": "Enter prompt text into message composer",
         "locator": { "role": "AXTextArea", "name": { "contains": "Ask" } },
         "action": { "type": "set_text", "value": "{{prompt_text}}" },
         "expect": { "valueContains": "{{prompt_text}}", "timeoutMs": 1000 }
       }
     ]
   }
   ```
3. **Zero-Token Deterministic Replay:** `vcud` executes steps locally using the 4-tier locator cascade + `AXObserver` auto-waiting + postcondition verification—completing in <2 s with **zero LLM tokens**.
4. **Single-Step LLM Self-Healing:** If a UI update breaks Step *k* (locator fails or postcondition times out), `vcud` **halts immediately** (never executing Step *k+1* blindly!), returns `{ failedStep, expectedLocator, currentCompactDiff, optionalCrop }` to the calling AI agent, lets the LLM resolve *just* Step *k*, resumes deterministic replay for Steps *k+1..N*, and proposes a diff to update the skill's fingerprint (applied only with policy/user approval).

#### Why It Matters for Our Measured Facts
- **C4 & C6:** Eliminates repeated full-tree LLM exploration and guarantees every replayed step is verified by read-back rather than firing blind delays (`sleep 1 && click`).
- **24h Reliability:** Deterministic execution with explicit postconditions achieves orders-of-magnitude higher reliability over 30-day unattended runs than re-prompting an LLM from scratch each hour.

#### How to Build It with Public APIs
- Built entirely on top of `vcud`'s Locator Engine (4.1), Shadow Tree (4.2), and Act-Then-Verify Loop (4.3).
- Human demo recording uses listen-only `CGEvent.tapCreate(..., options: .listenOnly, ...)` (public API, requires Accessibility TCC already held by `vcud`) + `AXUIElementCopyElementAtPosition` at click timestamps to lift raw clicks into semantic fingerprints.

#### Risks
- **Over-parameterized / branching UIs:** Modals, consent popups, or A/B tests can appear mid-replay. *Mitigation:* Declarative `preconditions` and `onUnexpectedModal` hooks, plus instant halt-and-escalate to the LLM on any unverified step.
- **Silent drift in self-healing:** Auto-updating a skill without review could bind it to the wrong button. *Mitigation:* Self-healed patches are stored as *candidate revisions* requiring either human approval or ≥2 verified dry-runs before promotion.

#### Concrete `vcu-probe` + `launchd` Experiment to Prove or Kill It
- **Experiment E10 (`replay-test`):** Record a 4-step Antigravity skill (New Conversation → focus composer → insert parameterized text → clear text), replay it 5 times across window resizes and sidebar toggles with zero LLM calls, then deliberately corrupt Step 2's locator to confirm immediate safe halt + structured diff emission.
  - *Prove:* 5/5 clean replays (<3 s total each) with 100% read-back verification, and 0 out-of-order steps executed on induced failure.

---

### 4.7 Defense-in-Depth Safety: Allow-Lists, Intent Confirmations, Audit & Kill Switch

#### Design
A resident daemon with Accessibility + Screen Recording + Event Posting running 24h on a user's primary Mac is a **high-privilege capability**. `vcu` enforces defense in depth inside `vcud` (never trusting the MCP client or LLM prompt):

1. **Identity-Bound Default-Deny Allow-List (`~/.config/vcu/policy.toml`):**
   - Apps are authorized by **`bundleIdentifier` + code-signing Team ID / designated requirement** (preventing a rogue binary named `"Antigravity"` from hijacking policy).
   - Hardcoded **Never-Touch Deny-List** enforced in code (cannot be overridden by MCP): `com.apple.SecurityAgent`, `com.apple.loginwindow`, `com.apple.keychainaccess`, password managers (`1Password`, `Bitwarden`, `Passwords.app`), and TCC/Privacy panes in System Settings.
   - Fine-grained per-app capabilities: e.g., `System Settings` = `["observe"]` by default; `Antigravity` = `["observe", "semantic", "bg_type"]`; `Chrome` = `["observe", "semantic", "cdp"]` with URL/title deny patterns (`*bank*`, `*checkout*`, `*billing*`, `*accounts.google.com/signin*`).

2. **Risk-Tiered Intent-Level Confirmations:**
   Every `vcu_act` requires an agent-supplied `intent` and is classified by `vcud` using **both** target context and element semantics (button labels matching `Delete|Remove|Publish|Purchase|Pay|Transfer|Send|Grant|Allow|Erase` automatically escalate risk regardless of what the agent claims!):
   - **R0 (Observe/Read):** Auto-allowed on allow-listed apps. `AXSecureTextField` values are stripped unconditionally before leaving `vcud`.
   - **R1 (Reversible Navigation / Draft Editing):** Auto-allowed on allow-listed apps.
   - **R2 (External / State-Committing — Send, Publish, Export, Change Setting):** Policy-gated; supports **asynchronous human confirmation** via native macOS `UNUserNotificationCenter` actionable banner (Approve / Deny / Kill), menu-bar popover, or optional signed webhook (e.g., Slack/Telegram) with strict TTL (default 5 min, **fail-closed deny** on timeout).
   - **R3 (Destructive / Credential / Privilege Escalation):** Blocked unconditionally in unattended mode; requires interactive local Touch ID (`LAContext`) approval if explicitly enabled.

3. **Tamper-Evident, Privacy-Preserving Audit Log:**
   - Append-only JSONL at `~/Library/Logs/vcu/audit.jsonl` (`0600`).
   - Each record includes: `seq`, `prevSha256`, `ts`, `agentId`, `clientPid`, `bundleId`, `pid`, `windowId`, `action`, `locatorSummary`, `intent`, `riskTier`, `policyDecision`, `tierUsed`, `verified`, `elapsedMs`.
   - **Strictly omitted** (per `docs/DESIGN.md`): screenshots, raw typed text, `AXValue` strings, and passwords.

4. **Multi-Channel Instant Kill Switch + Human-Always-Wins Yield:**
   - **Global Hardware Hotkey:** `Ctrl+Option+Cmd+Escape` registered via Carbon `RegisterEventHotKey` (works even if UI is frozen or agents spam RPCs).
   - **Menu-Bar Emergency Stop** + **CLI (`vcu kill`)** + **Filesystem Sentinel (`~/.config/vcu/KILL`)**.
   - **Human-Always-Wins Yield:** Before any Tier-3 synthetic event, `vcud` checks `CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved)` and `.keyDown`. If the human touched the physical mouse/keyboard within the last 1.5 s (or moved cursor into an agent-leased window), `vcud` immediately pauses synthetic input on that window until idle.
   - **Anomaly Circuit Breaker:** Automatically trips into paused state if an agent triggers ≥3 consecutive denied-app attempts or ≥5 consecutive verification failures.
   - When tripped, the kill switch atomically: (1) rejects new RPCs, (2) cancels all queued `PidExecutor` tasks, (3) releases all `IOPMAssertion`s, and (4) requires explicit local human re-arm (`vcu resume`).

#### Why It Matters for Our Measured Facts
- **C1, C2, C7:** Prompt injection inside a web page (YouTube comment, email, web app) or a runaway agent loop could otherwise abuse a 24h TCC-trusted daemon. Binding permissions to `vcud` with peer-UID auth, label-based risk escalation, secret redaction, and an instant kill switch keeps blast radius strictly bounded.

#### How to Build It with Public APIs
- Peer auth: `getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, ...)` / `getpeereid(fd, &uid, &gid)`.
- Target signing verification: `SecCodeCopyGuestWithAttributes` + `SecCodeCheckValidity` (`Security.framework`).
- Hotkey: `RegisterEventHotKey` (`Carbon.HIToolbox`).
- Human idle check: `CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: ...)`.
- Notifications & Biometrics: `UNUserNotificationCenter` (`UserNotifications`), `LAContext` (`LocalAuthentication`).
- Audit chain: `CryptoKit.SHA256`.

#### Risks
- **Semantic label evasion:** A localized UI (Japanese `"削除"` / `"公開"`) or icon-only destructive button could bypass an English-only keyword regex. *Mitigation:* Maintain multilingual destructive-verb tables (`Delete/削除/消去`, `Publish/公開`, `Send/送信`, `Pay/購入/支払`) plus structural role checks (`AXDefaultButton` inside `AXSheet`/`AXDialog` always escalates to R2!).
- **Notification fatigue:** Too many R2 prompts cause users to blindly click Approve. *Mitigation:* Scope R2 confirmations to genuinely irreversible/external actions and support session-scoped grants (e.g., "Approve Premiere exports for 2 hours").

#### Concrete `vcu-probe` + `launchd` Experiment to Prove or Kill It
- **Experiment E9 (`safetybench`):** Run a 50-action synthetic loop in a test harness with (1) an injected `AXSecureTextField`, (2) an out-of-policy bundle target, (3) a simulated physical mouse move mid-run, and (4) a kill-sentinel trigger at action #10.
  - *Prove:* 0 actions execute after kill signal (<10 ms cutoff), 0 secure values appear in audit JSONL, hash chain validates 100%, denied target rejected in <1 ms, and synthetic input pauses cleanly on physical HID activity.

---

## 5. Cross-Platform Core Engine Contract & Windows 11 Backend

To add Windows 11 later without rewriting MCP tools, locators, diffing, skills, or safety policy, `vcu` isolates OS specifics behind a narrow `PlatformBackend` protocol (implementable in Swift on macOS and Rust/C# on Windows, sharing a canonical JSON-RPC/Protobuf schema with `vcu-mcp`):

```text
PlatformBackend {
  sessionState()            -> SessionState { onConsole, locked, displayAwake, interactiveDesktop }
  listTargets()             -> [TargetDescriptor] // bundle/exe, signing, pid, startTime, windows[]
  queryTree(target, spec)   -> SemanticSnapshot   // batched property fetch + optional native search
  subscribe(target, cb)     -> ObserverToken      // event-driven mutations
  performSemantic(ref, op)  -> ActionResult       // press, focus, selectRange, setSelectedText, setValue, menu
  captureWindow(winId, rect)-> CapturedFrame      // single-window image + scale + timestamp
  postBackgroundInput(op)   -> PostResult         // window-scoped background input (unlocked only)
  manageDisplay(op)         -> DisplayLease       // tile on secondary/virtual display, power assertion
}
```

### macOS 15+ (`vcu-macos`) vs. Windows 11 (`vcu-win11`) Parity Matrix

| Capability | macOS 15+ (`vcu-macos`) | Windows 11 (`vcu-win11`) | Parity Notes / Caveats |
|---|---|---|---|
| **Service & IPC** | `launchd` agent (`gui/<uid>`), Unix socket (`0600`), `LOCAL_PEERCRED` | User-session Tray/Scheduled Task daemon, Named Pipe with owner-only DACL (`GetNamedPipeClientProcessId`) | Identical MCP JSON-RPC bridge (`vcu-mcp`) |
| **Target Identity** | `NSRunningApplication`, `SecCodeCopyGuestWithAttributes`, `CGWindowListCopyWindowInfo` | `OpenProcess` + Authenticode (`WinVerifyTrust`), `EnumWindows`, `DwmGetWindowAttribute` | Both bind handles to `(pid, createTime, hwnd/windowId)` |
| **Batched Semantic Read** | `AXUIElementCopyMultipleAttributeValues` + `AXUIElementsForSearchPredicate` | `IUIAutomation` + `IUIAutomationCacheRequest` + `FindAllBuildCache` / `TreeWalker` | UIA `CacheRequest` is even cleaner than macOS AX batching |
| **Event-Driven Diffs** | `AXObserver` on `CFRunLoop` | `AddAutomationEventHandler`, `AddStructureChangedEventHandler`, `AddPropertyChangedEventHandler` | Same 50 ms debounced Shadow Tree in core |
| **Semantic Actions** | `AXPress`, `AXFocused`, `AXSelectedTextRange`+`AXSelectedText`, `AXValue`, `AXMenuBar` | UIA Patterns: `InvokePattern`, `ValuePattern`, `TextPattern`/`TextEditPattern`, `TogglePattern`, `ExpandCollapsePattern` | Both avoid stealing the physical pointer |
| **Single-Window Capture** | `ScreenCaptureKit` (`desktopIndependentWindow:`) | `Windows.Graphics.Capture` (`IGraphicsCaptureItemInterop::CreateForWindow`) | **WGC advantage:** captures fully occluded windows reliably on active desktop |
| **Background Input** | `CGEventPostToPid` (verified non-overlap, unlocked console) | `PostMessage`/`SendMessage` (`WM_CHAR`, `WM_LBUTTONDOWN` where honored); `SendInput` strictly gated to foreground/VM mode | DirectX/Electron apps on Win11 often ignore `PostMessage`; prefer UIA/CDP first |
| **Virtual Display / Isolation** | Secondary/EDID dummy plug + `AXPosition`/`AXSize` tiling (optional `Virtualization.framework` guest) | Indirect Display Driver (IDD virtual monitor) + `IVirtualDesktopManager` / Hyper-V / Windows Sandbox | Windows IDD is a public WDK/UMDF driver model |
| **Locked / Display-Sleep Reality** | Display sleep drops `AXWindows` & causes SCK `-3811`; test wake-without-unlock & dummy display (E1/E6/E8) | Locked session / disconnected RDP suspends DWM rendering (WGC times out/blacks out); UIA may stall on suspended pumps | For 24h unattended Windows 11: use CDP/UIA + persistent console session (or dedicated Hyper-V/VM desktop) |

---

## 6. Phased MVP Plan with Acceptance Tests

### Phase 0 — Hypothesis Validation (1–2 Days, `vcu-probe` only)
**Goal:** Execute Experiments **E1–E8** via one-shot `launchd` plists (`KeepAlive=false`, signed `"vcu Local Signing"`) to lock down OS ground truth before writing daemon code.
- **Deliverables:** Extended `vcu-probe` subcommands + `docs/EXPERIMENTS-RESULTS.md` with raw JSON evidence.
- **Acceptance Tests:**
  - `AT-0.1`: E1 + E6 + E8 definitively identify the winning public-API 24h sleep/lock strategy (with exact node counts and SCK status).
  - `AT-0.2`: E2 proves ≥4x AX speedup on Antigravity (<2 s full batched walk or <50 ms search predicate).
  - `AT-0.3`: E3 identifies ≥1 zero-pointer insert+delete method on Antigravity's `AXTextArea` with 5/5 verified read-backs.

### Phase 1 — Core Resident Engine & MCP MVP (1–2 Weeks)
**Goal:** Working `vcud` (`launchd` resident agent) + `vcu-mcp` (stdio bridge) usable by Claude, Codex, and Gemini on Antigravity, Chrome, and System Settings (unlocked + background, zero pointer stealing).
- **Deliverables:**
  - Unix socket IPC with `LOCAL_PEERCRED` auth; self-signed build script preserving TCC across rebuilds.
  - Batched AX driver + 4-tier Semantic Locator & Fingerprint resolver.
  - Act-then-verify engine with winning rich-text pipeline from E3.
  - Policy engine (code-signed allow-list, hardcoded deny-list, `AXSecureTextField` redaction, hash-chained audit log, global hotkey + CLI kill switch).
- **Acceptance Tests:**
  - `AT-1.1` *(Zero Pointer Interference)*: While the user continuously moves the mouse and types in Notes/Terminal, an MCP client opens a new conversation in background Antigravity, enters a 100-char prompt, replaces half of it, and verifies read-back—physical cursor moves 0 px and focus never leaves Notes/Terminal.
  - `AT-1.2` *(Index Immunity)*: Agent resolves and presses 10 controls across Antigravity and Chrome after resizing windows and mutating node counts by >20%—≥95% first-try success, 0 wrong-element clicks.
  - `AT-1.3` *(Safety & Kill Switch)*: Attempting to read `AXSecureTextField` returns redacted placeholder; attempting an unlisted app returns `PolicyDenied`; triggering kill switch halts an in-flight 20-step batch within <50 ms with 0 post-kill actions in `audit.jsonl`.
  - `AT-1.4` *(Cross-Client MCP)*: Claude, Codex, and Gemini each invoke `vcu_status`, `vcu_observe`, and `vcu_act` via `vcu-mcp` without needing TCC grants on the client hosts.

### Phase 2 — Event-Driven Diffs, 24h Sleep Resilience & Chrome CDP (1–2 Weeks)
**Goal:** True 24h unattended reliability and sub-100 ms observation.
- **Deliverables:**
  - `AXObserver`-backed Shadow Semantic Tree with revisioned compact diffs (`vcu_observe(mode: "diff")`) and `vcu_wait`.
  - Production implementation of the winning sleep/lock strategy from Phase 0 (cached handles + dummy display / scoped `IOPMAssertion` behind intact lock screen).
  - Opt-in loopback Chrome CDP driver (`Tier 1`) for Chrome & YouTube Studio.
  - Proactive TCC health monitoring (warning before 30-day macOS 15 ScreenCaptureKit expiry).
- **Acceptance Tests:**
  - `AT-2.1` *(24h Soak Test)*: Overnight 8-hour unattended run with MacBook display asleep/locked: scheduled agent executes 16 periodic observation+semantic tasks (every 30 min) across Antigravity and Chrome/YouTube Studio with ≥95% success, 0 security-lock weakenings, and <2% average idle CPU.
  - `AT-2.2` *(Diff Efficiency)*: `vcu_observe(mode: "diff")` returns accurate deltas in <50 ms and uses <15% of the byte size of a full snapshot.

### Phase 3 — Multi-Agent Virtual Workspaces, Hybrid Vision & Semantic Skills (2–3 Weeks)
**Goal:** Concurrent multi-agent operation, opaque-canvas support (Premiere), and zero-token skill replay.
- **Deliverables:**
  - Window Lease Manager + per-agent `vptr` + automatic non-overlapping tiling on secondary/Agent Display + optional click-through cursor overlay.
  - Hybrid Vision driver (`ScreenCaptureKit` single-window crop + Apple Vision `VNRecognizeTextRequest` OCR) and optional Adobe UXP bridge for Premiere Pro.
  - Record-and-replay semantic skill compiler (`vcu_skill_record` / `vcu_skill_run`) with single-step LLM self-healing.
  - R2 async human confirmation via `UNUserNotificationCenter`.
- **Acceptance Tests:**
  - `AT-3.1` *(True Multi-Agent Concurrency)*: Agent A (Claude) drives Antigravity while Agent B (Gemini) drives Chrome/YouTube Studio and Agent C (Codex) inspects Premiere simultaneously for 5 minutes—0 race errors, 0 physical pointer steals, clean per-agent audit attribution.
  - `AT-3.2` *(Skill Replay & Self-Heal)*: Recorded 5-step workflow replays 5/5 times in <3 s with 0 LLM tokens; after breaking one button label, `vcu_skill_run` halts cleanly at that exact step and recovers via 1 LLM repair call.
  - `AT-3.3` *(R2 Confirmation)*: Clicking a `"Publish"` button triggers a macOS actionable notification and blocks execution until clicked; timing out denies cleanly.

### Phase 4 — Windows 11 Backend (`vcu-win11`) (2–3 Weeks)
**Goal:** Cross-platform fleet parity running the exact same MCP tools and semantic skill definitions on Windows 11.
- **Deliverables:**
  - `vcu-win11` daemon implementing `PlatformBackend` via `IUIAutomation` (`CacheRequest` + Patterns + Event Handlers), `Windows.Graphics.Capture`, Named Pipe IPC, and Chrome CDP adapter.
- **Acceptance Tests:**
  - `AT-4.1` *(Skill Portability)*: A Chrome/YouTube Studio semantic skill recorded on macOS replays unmodified on Windows 11 with 100% read-back verification.
  - `AT-4.2` *(Occluded Background Capture & UIA)*: WGC captures a fully occluded Windows app while UIA drives controls in the background without moving the user's cursor.

---

## 7. Ranked Experiment List (Value / Effort)

### Scoring Rubric
- **Value (1–5):** Impact on de-risking the architecture and unblocking measured constraints (`C1–C7`). `5` = unlocks core feasibility or eliminates a measured blocker.
- **Effort (1–5):** Implementation + test-setup complexity in `vcu-probe` (`1` = <30 min Swift tweak; `2` = 1–2 h probe subcommand; `3` = half-day harness/external setup).
- **Execution Discipline (from `C1`, `C2`):** Build with `swift build -c release`, re-sign with `"vcu Local Signing"`, and run every experiment via a one-shot `launchd` plist in `gui/<uid>` with `<key>KeepAlive</key><false/>` (never `launchctl submit`, never from a host shell).

### One-Shot `launchd` Runner Pattern
```xml
<!-- ~/Library/LaunchAgents/local.vcu.exp.plist (bootstrap -> wait -> bootout) -->
<plist version="1.0"><dict>
  <key>Label</key><string>local.vcu.exp</string>
  <key>ProgramArguments</key><array>
    <string>/path/to/vcu-probe</string>
    <string>sleepwake</string><string>12345</string><string>180</string><string>--accessory</string>
  </array>
  <key>KeepAlive</key><false/>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>/tmp/vcu-exp.out.jsonl</string>
  <key>StandardErrorPath</key><string>/tmp/vcu-exp.err.log</string>
</dict></plist>
```

### Ranked Experiments Table

| Rank | ID | Experiment | Value | Effort | V/E | Subsystem Tested | Prove / Kill Criterion |
|---:|---|---|---:|---:|---:|---|---|
| **1** | **E1** | **Cached `AXWindow`/`AXWebArea` + `IOPMAssertionDeclareUserActivity` While Locked** (`sleepwake`) | 5.0 | 1.5 | **3.33** | 4.4 Display Sleep & Lock | **Prove:** Cached handle OR wake-without-unlock restores ≥500 nodes & ≥1 `AXWebArea` (and/or clears SCK `-3811`) while `CGSSessionScreenIsLocked` stays `true`. **Kill:** Both return 0 windows while locked → pivot 24h path to E8/E12. |
| **2** | **E2** | **Batched `AXUIElementCopyMultipleAttributeValues` + `AXUIElementsForSearchPredicate`** (`bench-ax`) | 5.0 | 1.5 | **3.33** | 4.1 Semantic Locators | **Prove:** Full batched walk <2.0 s (≥5x faster than 10 s); search predicate finds Antigravity/Chrome element in <50 ms. **Kill:** Predicate unsupported/incomplete on Electron → use batched walk only. |
| **3** | **E3** | **Rich-Editor Insert & Delete Matrix + Read-Back** (`editprobe`) | 5.0 | 2.0 | **2.50** | 4.3 Act-Then-Verify | **Prove:** ≥1 zero-pointer method (`AXSelectedText`, `AXMenuBar` Edit, or paced `CGEventPostToPid` w/ flags) achieves 5/5 verified inserts AND deletes in Antigravity's `AXTextArea` in <500 ms. **Kill:** Drop any tier failing read-back. |
| **4** | **E4** | **`AXObserver` Fidelity & Incremental Shadow-Tree Diffs** (`diffprobe`) | 4.5 | 2.0 | **2.25** | 4.2 Event-Driven Diffs | **Prove:** ≥90% of 5 Antigravity/Chrome UI mutations trigger notifications in <250 ms; shadow diff matches batched walk; idle CPU <2%. **Kill:** <50% delivery → downgrade observer to wakeup hint + on-demand batched diff. |
| **5** | **E5** | **Semantic Fingerprint Stability Across Drift & Restarts** (`fingerprint` / `resolve-fp`) | 4.5 | 2.0 | **2.25** | 4.1 Semantic Locators | **Prove:** ≥95% unique resolution across scroll/resize/sidebar/new-chat drift, ≥85% across restart, **0** false-positive matches. **Kill/Tune:** Any false match raises threshold/margin. |
| **6** | **E6** | **Leased `PreventUserIdleDisplaySleep` Across Explicit Lock (`Ctrl+Cmd+Q`)** (`sleephold`) | 4.5 | 2.0 | **2.25** | 4.4 Display Sleep & Lock | **Prove:** Holding assertion during explicit lock keeps `AXWindows` & SCK alive for 120 s behind intact lock screen, and releasing lets display sleep normally. **Kill:** macOS overrides assertion on explicit lock. |
| **7** | **E7** | **Same-PID Multi-Window `CGEventPostToPid` Routing w/ Non-Overlapping Tiling** (`multiprobe`) | 4.0 | 2.0 | **2.00** | 4.5 Virtual Pointers | **Prove:** Alternating background clicks to two non-overlapping Chrome/Antigravity windows route 100% to target window with 0 cursor movement. **Kill:** Bleed to `AXMainWindow` → restrict same-PID coordinate fallback to 1 window. |
| **8** | **E8** | **Secondary / EDID Dummy Display Survival While Primary Sleeps** (`dummy-display`) | 4.5 | 2.5 | **1.80** | 4.4 & 4.5 Virtual Display | **Prove:** Window tiled on dummy HDMI/USB-C display keeps full `AXWebArea` and SCK capture alive (no `-3811`) while built-in display sleeps/dims. **Kill:** Display sleep suspends all displays globally. |
| **9** | **E12** | **Chrome Loopback CDP Under Display Sleep & Lock** (`cdp-sleep`) | 4.5 | 2.5 | **1.80** | 4.5 App Adapters | **Prove:** Loopback CDP reads full AX/DOM tree and executes click/type on YouTube Studio while display is asleep and locked (100% sleep-immune). **Kill:** Throttling freezes renderer even over CDP. |
| **10** | **E9** | **Safety Policy, Secret Redaction, Human Yield & Kill-Switch Cutoff** (`safetybench`) | 4.0 | 2.5 | **1.60** | 4.7 Safety | **Prove:** <10 ms cutoff on kill sentinel, 0 post-kill actions, 0 `AXSecureTextField` leaks in audit JSONL, valid SHA-256 chain, automatic pause on HID mouse movement. |
| **11** | **E10** | **Semantic Skill Record/Replay + Induced-Failure Halt** (`replay-test`) | 4.0 | 3.0 | **1.33** | 4.6 Semantic Skills | **Prove:** 5/5 zero-LLM replays (<3 s each) across resizes + immediate safe halt with compact diff when Step 2 label is deliberately broken. |
| **12** | **E11** | **Premiere Pro Hybrid SCK + Vision OCR Grounding & Background Click** (`visionprobe`) | 3.5 | 3.0 | **1.17** | 4.5 Hybrid Vision | **Prove:** `VNRecognizeTextRequest` locates Premiere panel controls in <150 ms with ≥95% bbox accuracy and background `CGEventPostToPid` activates target without stealing cursor. **Kill:** Premiere ignores background clicks → prioritize Adobe UXP adapter. |
