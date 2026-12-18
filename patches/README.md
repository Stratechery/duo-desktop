# Patches to Glass Act

Glass Act (https://github.com/brianmario/glassact, MIT) is pinned at the commit in `app/GLASSACT_COMMIT` (release v26.11.4).
Nothing of Glass Act is copied into this repository; these patches change it at build time.

- `app/GLASSACT_PATCHES`: the patches the iPhone app's viewer library is built with. `app/scripts/fetch-glassact.sh`
  applies them to `vendor/glassact`, and `app/scripts/check-glassact.sh` refuses a copy with anything else in it.
- `patches/HOST_PATCHES`: the Mac Host's own list, on its own pin `patches/HOST_GLASSACT_COMMIT` (Glass Act
  v26.12.7, since build 101). `host/prepare-host.sh` applies them to `vendor/glassact-host`. Glass Act v26.12.7 took
  most of the earlier Host changes; the list carries only the ones it did not take.

Every change inside the patched files is marked `Duo Screens build` (the project's old name).

| Patch | What it does |
|---|---|
| `testhost-input-log-and-release.patch` | Test host only: logs every key, click and scroll it receives, and lets go of held keys and buttons when a session ends, as the real Host does. Used by the UI tests. |
| `testhost-picture-size.patch` | Test host only: `--picture-steps` sends a smaller picture than the screen, as the real Host does on a slow link. |
| `host-main-display-only.patch` | Host: shares the main display by default; "Choose Display…" is hidden; never falls back to "the first display listed". |
| `glassact-multiscreen-M2.patch` | Library + test host: messages to list a Mac's screens and pick one (DISPLAY_LIST, DISPLAY_SELECT, DISPLAY_SELECTED). `glassact-testhost --displays` shows four fake screens. |
| `host-multiscreen-M3.patch` | Host: shares the screen the phone picked (main if none), sends the list when screens change, keeps the pointer and clicks inside the shown screen. Resolution and virtual-display modes become Scale. |
| `glassact-typing-notices.patch` | Library + Host: tells the phone when the Mac's screen is locked, and where the text cursor is (a position only; never any text). |
| `glassact-overview-snapshots.patch` | Library + Host: small still pictures of each screen for the phone's overview. |
| `glassact-auto-unlock.patch` | Library + Host: the phone can send the Mac's password to unlock a locked screen. The Host types it only if the screen is still locked, and never logs it. |
| `duo-terminal-key-install-on-main.patch` | Library + Host: the phone can ask the Host to add the phone's SSH key to the Mac account's `~/.ssh/authorized_keys`, for the Terminal view. Only for a phone the Mac's user approved, that may control the Mac (not "view only", not an agent). Also the review fixes: each message is handled only by the connection that sent it. |
| `duo-terminal-key-other-keys.patch` | Library + Host: when the Host adds a key, it also says how many other Duo Desktop keys the account already has, so the phone can show "This Mac also has N other Duo Desktop keys". Each key line Duo Desktop writes is named with the device's name. Additive: one optional number at the end of the existing answer. |
| `host-macos15-setup-window.patch` | Host only (v26.11.4): fixes a crash of the first-start setup window on macOS 15. Glass Act v26.12.7 has the fix. |

The Host on v26.12.7 (`patches/HOST_PATCHES`), in this order:

| Patch | What it does |
|---|---|
| `host-user-activity-release-v26.12.7.patch` | Host: keeps one "user is active" declaration and ends it when no viewer and no display-wake retry needs it, so the Mac can go idle again after a session. |
| `host-duo-name-v26.12.7.patch` | Host: the name Glass Act Host for Duo Desktop in its window, menu and status words. |
| `host-screen-lock-v26.12.7.patch` | Host: tells the phone when the Mac's screen is locked (the same message and bytes as `glassact-typing-notices.patch`), derived from Glass Act's own notice. |
| `host-terminal-key-install-v26.12.7.patch` | Host: the Terminal key install of `duo-terminal-key-install-on-main.patch` and `duo-terminal-key-other-keys.patch`, through v26.12.7's sandboxed network service. The `authorized_keys` write runs in the Host app, only for a key the Mac approved as a person's viewer, with control, and not while an agent drives the session. |
| `host-any-layout-keys-v26.12.7.patch` | Host: reads the Mac's own keyboard layout and finds the key that types a given character on it (Dvorak, AZERTY and so on). Changes nothing by itself. |
| `host-any-layout-keys-injector-v26.12.7.patch` | Host: uses that, so a character the phone sends is typed on the Mac's current layout; held keys and repeats are released the same way. Keys without a character are unchanged. |

All the new messages are additive: an older Host ignores them, and an older app never sends them.
