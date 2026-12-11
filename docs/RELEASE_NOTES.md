Use a Windows PC as another screen for your Mac, over Wi-Fi — or up to four PCs at once, each a
screen of its own.

## New in 1.1

- **A password instead of a code.** Set one on the Mac (Settings, ⌘,). A new PC then picks the
  Mac in its list and types it, as for a Wi-Fi network; nothing to click on the Mac. Without a
  password, pairing works as before, with a code.
- **From another network.** With Tailscale (free for personal use) on the Mac and the PC, signed
  in to one account, the PC lists the Mac wherever it is.
- **Extend or Mirror** at the top of the Mac's window: each PC one more screen, or every PC the
  same as the Mac's screen.
- **Resolution** for each PC's screen, beside its name on the Mac (and in System Settings →
  Displays); it changes at once and the windows stay. The picture also follows a resolution or
  mirroring chosen in System Settings, without flickering edges.
- **The Dock** comes to a PC's screen, over full-screen apps too, when the pointer rests at its
  bottom.
- **Rename** a PC from the ⋯ beside its screen. A PC that wants to pair is easier to notice.

## Download

| | |
|---|---|
| **Mac** | `ExternalDisplay-….dmg` |
| **Windows** | `ExternalDisplay-…-Setup.exe` — or `ExternalDisplayReceiver-…-win64.zip`, the same app without installing |

You need a Mac with macOS 13 or newer and a Windows 10/11 PC (64-bit), on the same Wi-Fi (or both
with Tailscale).

## Install

**On the Mac:** open the .dmg and drag **External Display** to **Applications**. The first time you
open it macOS says it cannot check the app: System Settings → Privacy & Security → **Open Anyway**.
Allow **Screen Recording** (then reopen the app) and **Accessibility** when asked, and click **Start**.

**On Windows:** run the Setup. If it says "Windows protected your PC": **More info** → **Run anyway**.
Open **External Display** from the Start menu; allow **Private networks** if the firewall asks.

**Connect once:** choose the Mac on the PC and type its password (or the code the Mac shows, then
**Pair** on the Mac). The PC's screen is now one more display of the Mac: drag windows onto it.

## Keys on the PC

**F3** the PC's mouse and keyboard to the Mac · **F9** ask for them when another PC has them ·
**F10** a second screen on the PC's second monitor · **F6** the Mac's screens, another Mac ·
**F11** full screen · **Esc** quit (asks first)

More: [install guide](https://github.com/alifalahad/External-Display-Mac--Windows-/blob/main/docs/INSTALL.md) ·
[if something does not work](https://github.com/alifalahad/External-Display-Mac--Windows-/blob/main/docs/TROUBLESHOOTING.md)
