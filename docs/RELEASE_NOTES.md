Use a Windows PC as another screen for your Mac, over Wi-Fi — or up to four PCs at once, each a
screen of its own.

## New in 1.1.1

- **Sharp text.** A PC's screen is drawn as Retina and sent at the PC's own pixels, which it shows
  1:1, the way macOS's scaled resolutions look on a Mac's own screen. Before, a PC at 125 % got
  a smaller picture that it stretched, which blurred every letter. Mirror fits the Mac's screen
  into the PC's pixels the same way. Coloured text loses a faint colour fringe. A picture that
  must be scaled (a window on the PC) uses a sharper filter. It costs the Mac's encoder a little
  more time (about 3 ms a frame at 1920×1080 on an M2), so it applies where it costs no frames:
  not at 120 FPS, not on Battery Saver, not when screens would lose frames sharing the encoder.
  Settings → Picture → **Sharp text** turns it off. On the PC, **F2** says `1:1` when it is on.
- **Quicker on Balanced.** A PC's screen refreshes at 120 Hz on the Mac also for Balanced's 60 FPS,
  as on High: a change reaches the stream 8–10 ms sooner. Battery Saver stays at 60 Hz.
- **Mirror as macOS mirrors.** In Mirror, each PC keeps a screen of its own, mirrored with the
  Mac's, so System Settings → Displays lists it again with *Optimize for*, and the app offers the
  same choice beside Extend and Mirror. **This Mac:** the PCs show the Mac's picture. **A PC:** its
  picture fills its screen, and the Mac's screen shows it with bars. A choice made in System
  Settings shows in the app, and the other way round.
- **Resolution while mirrored:** beside the PC's name: the PC's own sizes when optimized for the PC,
  the Mac's own (as System Settings lists them) when optimized for this Mac.
- **The Dock** now also comes when Windows leaves its taskbar over the picture at the bottom of a
  full-screen window: the push at the bottom reaches the Mac. Pushing on brings it again.
- **Updates keep the Mac's permissions.** Screen Recording and Accessibility stay allowed from
  version to version (one signing certificate for every release). Coming from 1.1.0 or older,
  macOS asks once more: the app clears its old entries itself, so one switch each allows it — no
  removing and adding it in System Settings.
- **Settings take typing** when the Mac app runs from Xcode (the keys went to Xcode before).
- **Another network:** the PC says what Tailscale still needs (install, sign in, connect), and the
  Mac's Settings open Tailscale when it is installed but not connected.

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
