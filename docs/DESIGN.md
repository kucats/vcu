# Resident computer-use service

A per-user launchd agent would own the native backend inside the user's GUI login session. Claude, Codex and Gemini could each launch a small stdio MCP bridge. Bridges would connect to one Unix-domain socket in a user-only directory. The service would validate the peer UID, enforce an app allow-list, and serialize actions per target.

Clients would select an application and window. A target handle would bind the backend, application identity, PID, process lifetime and window ID. Closing a window or restarting the app would expire its handle. A snapshot would bind element indices to that target and a tree generation. On action, the service would verify the generation and target before pressing, setting a value or focusing an element.

Each window would have its own virtual pointer stored as window-local coordinates. Coordinate fallback would translate through the current window bounds and scale, then submit PID-directed events without moving the physical pointer. PID posting addresses a process. The backend would need evidence of correct window routing before advertising this fallback for multiple windows of the same app. Single-window screenshots would carry window ID, pixel dimensions, scale and timestamp.

A platform interface would expose target enumeration, window snapshots, element actions, pointer actions, capture and session state. A Windows 11 backend could implement these with UI Automation, Windows Graphics Capture, and, where the target supports it, PostMessage. SendInput acts on the input desktop and would require an explicit foreground mode. Each backend would advertise only verified targeting capabilities.

The service would audit target identity, operation, status and timing, omitting screenshots, text and AX values. A local kill switch would stop accepting operations, cancel queued actions and disable the agent. Allow-list checks would apply on every operation.

**Lock-dependent decisions.** Run the read-only matrix with the same target, TCC identity and display conditions before and during lock. Record whether enumeration, meaningful AX content and window imagery survive separately. Unknown or unmeasured capabilities would be unavailable to clients during lock. Input would pause on lock or loss of the active session. The read-only matrix provides no evidence of input delivery.
