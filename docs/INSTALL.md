# External Display — install and first start

External Display makes a Windows PC a second screen for a Mac, over Wi-Fi. You need:

- a Mac with macOS 13 (Ventura) or newer;
- a Windows 10 or 11 PC (64-bit);
- both on the same network (not a guest Wi-Fi) — or, for any other network, Tailscale on both
  ([below](#from-another-network)).

Download both apps from the project's GitHub **Releases** page:
**ExternalDisplay-….dmg** for the Mac, **ExternalDisplay-…-Setup.exe** for the PC (or the
**.zip**: the same PC app without installing). You don't need Xcode or Visual Studio.

## On the Mac

1. Open the `.dmg` and drag **External Display** onto **Applications**.
2. Open it from Applications. The app is not signed by a registered Apple developer, so macOS
   stops it the first time:
   - Click **Done** (not "Move to Trash").
   - Open System Settings → Privacy & Security, scroll down, and click **Open Anyway** next to
     "External Display". Confirm with your password, then **Open**.

   This is needed only once. (Or, in Terminal:
   `xattr -dr com.apple.quarantine "/Applications/External Display.app"`.)
3. Allow what macOS asks for:
   - **Screen Recording** (System Settings → Privacy & Security → Screen & System Audio
     Recording): turn on External Display, then quit and reopen the app.
   - **Accessibility** (same place → Accessibility): lets the PC's mouse and keyboard work on the
     Mac.
   - **Local Network**: allow it, so the PC can find the Mac.

   **Updating:** drag the new version onto the old one in Applications. It keeps both
   permissions. (Coming from 1.1.0 or older, macOS asks once more: the app clears the old entries
   itself, so just switch each one on.)
4. In the app, click **Start** (in the toolbar). Each PC that connects gets a screen of its own,
   the size of the PC's screen.

## On the PC

1. Run **ExternalDisplay-…-Setup.exe**. Windows may say "Windows protected your PC" (the app is
   not signed): click **More info**, then **Run anyway**. It installs for you alone, without an
   administrator.
2. Open **External Display** from the Start menu. Windows Firewall may ask about networks: allow
   **Private networks**.

   (From the **.zip** instead: unzip it somewhere of your own, such as Documents, not in Program
   Files — the app saves its settings next to itself — and double-click
   **ExternalDisplayReceiver.exe**.)
3. The PC finds the Mac by itself. If several Macs run the app, it lists them: choose one with
   ↑ ↓ and Enter, a click, or its number. The Mac you used last comes first, marked "last
   used", and connects by itself after 3 seconds unless you press a key.
4. If it finds nothing (some networks block finding devices), press **A** and type the address
   the Mac app shows while it waits for PCs. After 10 s the PC also says what
   it can see is wrong: no network, a *Public* network, or the firewall. Once connected, it
   remembers the address for next time.

## Connect them (once)

**With a password (easiest):** on the Mac, Settings (⌘,) → *This Mac on your PCs* → Password →
**Set…**. On the PC, choose the Mac and type that password, as for a Wi-Fi network. Nothing to
click on the Mac. A wrong password is said to be wrong; after five wrong ones the Mac takes none
for a minute (then longer).

**With a code (no password set):**
1. The Mac shows a 6-digit code, with the PC's name and address.
2. Type the code on the PC.
3. Click **Pair** on the Mac. If the name or address is not your PC's, click **Not my PC**.

Either way, from then on they connect without a password or code. Without a password, the first
PC pairs this way as soon as the Mac app starts listening; every later PC needs one click first
([below](#pairing-a-second-pc)).

## From another network

PCs on the Mac's Wi-Fi find it by themselves. For a PC anywhere else (another Wi-Fi, mobile data):

1. Install **Tailscale** (tailscale.com/download, free for personal use) on the Mac and on the PC,
   and sign in to both with the same account.
2. Open External Display on both. The PC lists the Mac, marked "another network (Tailscale)":
   choose it and type the password (or pair with a code).

That is all: from then on the PC finds the Mac by its name and connects with its password, from
any network, as on the same Wi-Fi. Without something on the internet in between, two computers on
different networks cannot find or reach each other (their routers stop it); Tailscale is that
something, private and encrypted, and nothing of the picture goes through anyone else's computer
when the two can reach each other directly.

The Mac's Settings say when Tailscale is ready on it (or open it, when it is installed but not
connected). When the PC finds no Mac, it says what Tailscale on the PC still needs. You can also
press **A** on the PC and type the Mac's Tailscale name, e.g. `alifs-macbook-air`.

## Choosing between Macs

The PC lists every Mac that runs the app on this network, and every Mac it is paired with:

- **The order:** Macs that answer on this network come first, then paired Macs it remembers from
  elsewhere ("not seen here now"). The Mac used last is at the top, marked "used last"; each row
  says under its name whether it is paired, asks for its password (a lock), needs a code, or is on
  another network (Tailscale).
- **Choose** with ↑ ↓ and **Enter**, a click, or the row's number. **F6** brings the list back
  from anywhere, also during a session.
- **By itself:** with one Mac it connects after a second. With several, it counts down 3 seconds
  for the Mac used last, if it is paired and on this network; any key stops the countdown.
  Several Macs, none used before: it waits for you. It never connects by itself to a Mac it has
  not paired with while a paired one is listed.
- **Two Macs with the same name** get a short tag from their ID ("Studio · 3f2a"). Better: give
  them different names (on the Mac: Settings, ⌘,, *This Mac on your PCs* → Name).
- **Moving around** (home and office, a different Mac in each): at each place the Mac that
  answers there is chosen. The other place's Mac stays in the list with its last address.
- **Not found** (guest Wi-Fi, offices): press **A** and type the address the Mac app shows while
  it waits for PCs. The PC remembers it once that Mac has proven who it is.
- **Switching** to another paired Mac needs no code: the PC keeps a pairing for each.

## Pairing a second PC

A Mac lets a new PC pair only when you ask for it, so nobody else's PC can put a request on your
screen.

1. On the Mac, choose **Pair a New PC…** in the toolbar's **PCs** menu. Pairing is open for
   2 minutes, or until one PC has paired.
2. On the new PC, choose the Mac. If the PC shows "Pairing is closed on …", the click came later:
   press **Enter** on the PC now.
3. Pair as the first time: the code from the Mac, typed on the PC, then **Pair** on the Mac.

Good to know:
- One new PC pairs at a time. A second one says "The Mac is busy pairing with another PC" and
  gets its turn by itself.
- Five pairings that do not finish (wrong codes, *Not my PC*, a PC that gave up) close pairing.
  Click **Pair a new PC…** again when your PC is ready.
- A request you did not expect: click **Not my PC**. Someone who only sees your code cannot use
  it: the *Pair* click decides.
- The new PC gets a screen of its own as soon as it has paired, if the Mac has room for one
  ([several PCs](#several-pcs)).

## Several PCs

**In short** (SCREENS.md S2–S5): every PC that connects gets a screen of its own on the Mac, up to
four, each at its own size. All of them are one Mac desktop: one PC at a time uses the mouse and
keyboard, and **F9** on another asks for them. A PC the Mac lets watch (*May watch other screens*)
shows another PC's screen, or the Mac's, with **F6**; the PC watched is told. The Mac's window lists
every screen, who controls and who watches, and what you can do with each; the Mac stays awake
while PCs are connected. Pair each PC once (above); after that they connect by themselves.

**A screen for each PC** (the Mac's choice above the preview, the default):
- Every PC that connects gets a screen of its own, up to four, each the size of that PC's screen
  (its logical size: a laptop at 150 % gets a screen of two thirds its pixels, with text as large
  as on its own desktop). Arrange them in System Settings → Displays: each one keeps its place.
  The Mac draws such a screen as Retina and sends the PC's own pixels, so text is sharp (1.1.2;
  **F2** on the PC says `1:1`).
- All screens are the same Mac, with one pointer and one keyboard. One PC uses the Mac's mouse
  and keyboard, at first the one that connected first. The others watch their own screens and
  say "Watching: ‘…’ uses the mouse and keyboard on …. F9 = ask for them."
- **F9** on a PC that watches asks for the mouse and keyboard. The Mac's setting for that PC
  (Paired PCs, *Mouse and keyboard*) decides: **F9 takes them** (at once), **F9 asks me first**
  (the Mac asks you: *Keep them* / *Give them*), or **never** (view only). The pointer moves to
  the middle of that PC's screen, and typing goes to the window in front there. The Mac shows
  "‘…’ has the mouse and keyboard now" with **Give back**.
- They are free, and F9 takes them without asking, when nobody has them, when the PC that has
  them drops off (they wait for it, as its screen does), or after 2 minutes without its input
  (change it at the bottom of Paired PCs). When that PC leaves for good, the one that has shown
  its screen longest gets them.
- The screens share the Mac's video encoder: with more screens, each may stream fewer frames a
  second (the Mac lists each screen's FPS). On an M2, two 1080p screens are as smooth as one.
- When the Mac shows all the screens it can, a new PC says "… is showing all the screens it can"
  and gets one as soon as one is free.
- When a PC leaves (Esc), its screen goes and the windows on it come to the Mac's screen. When it
  drops off (it sleeps, its Wi-Fi drops), its screen waits 30 seconds for it, windows and all.
- **Mirror the Mac's own screen on a PC:** that PC's **⋯** menu in the Mac's window → **Mirror this
  Mac's screen on it** (and **Show a screen of its own instead** to go back; *Shows this Mac's
  screen* in Paired PCs is the same). With several displays on the Mac, Settings chooses which.
- **The Dock on a PC's screen:** push the pointer against the bottom of that screen, as on any
  second display; the Dock comes there (the PC's picture pauses for that moment). Push at the
  bottom of the Mac's screen to bring it back. On the PC, use full screen (**F11**): in a window,
  the pointer leaves the picture at its bottom. While an app is full screen on the Mac's own
  screen, macOS keeps the Dock there.
- **May watch other screens** (Paired PCs, per PC, off by default): **F6** on that PC lists the
  Mac's screens — its own, the other PCs', and the Mac's own — and Enter shows the one chosen,
  for a class, a meeting, or helping someone. Its own screen stays on the Mac meanwhile. The PC
  whose screen it watches says "‘…’ is watching this screen", and the Mac's window lists who
  watches each screen (also the Mac's own). If that PC has the mouse and keyboard, they work on
  the screen it shows. A watcher whose connection is far slower than the others' is sent back to
  its own screen: it cannot spoil their picture. F6 a second time shows the list of Macs. A PC
  whose app is older than this version is never listed (its user could not be told).

**The Mac as a hub** (SCREENS.md S5):
- The window lists every screen: its size and frame rate, what the encoder sends, its PC's delay
  and round trip, who has the mouse and keyboard, who watches it, and how much of the encoder all
  screens use ("2 of 4 screens · encoder up to 47 %"). Each screen's **⋯** menu: **Move the front
  window here**, **Give the mouse and keyboard to ‘…’**, **Show in Displays Settings**, **Stop
  this screen…** (its windows come to the Mac's screen; the PC is disconnected until its user
  presses Enter there).
- **Move a window to a PC's screen:** the **External Display menu in the menu bar** (the screen
  icon) lists "Move the front window to ‘PC B’" for every screen, and "… to this Mac's screen".
  The window of the app you work in goes to the middle of that screen, made smaller if it does not
  fit. The same items are in the app's **Screens** menu. Needs Accessibility (asked for the PCs'
  mouse and keyboard anyway).
- **The Mac stays awake for its PCs** (*Keep this Mac awake* in Settings, ⌘,; on by default): while a PC is
  connected the Mac does not go to sleep when idle, also when the PCs only watch. While a PC shows
  a screen the Mac's own display stays on too: when it sleeps, the PCs' screens get no picture
  (measured on an M2). So the Mac does not lock by itself then: lock it (⌃⌘Q) when you leave it.
  On battery the window says this drains it. `pmset -g assertions` shows it as "External Display:
  PCs connected" and "… PCs show screens".
- **The lid:** closing a MacBook's lid puts it to sleep, PCs or not (macOS sleeps a closed MacBook
  unless a real external display, power and a keyboard are connected; the PCs' screens do not count).
  Keep the lid open; turn the brightness down if you like. When the Mac's displays sleep anyway
  (the lid, the lock key, a hot corner), the PCs' screens freeze and come back by themselves when
  the displays wake, windows and all.

**Two monitors on one PC** (SCREENS.md S6): a PC with a second monitor (a laptop with an external
one counts) can show a second screen of the Mac on it.
- Press **F10** on the PC. Its other monitor shows a second screen of the Mac, as large as that
  monitor; the Mac lists it as "‘PC A · 2’". It counts as a screen against the Mac's limit of four.
- On the Mac that screen sits beside the PC's first one, on the same side as the monitors on the
  PC (Windows Settings → System → Display, *Rearrange your displays*). So the pointer goes across
  from one monitor to the other as it does on the PC, and you can drag a Mac window from one to the
  other. Rearrange the monitors in Windows and the Mac follows. Should another of the Mac's
  displays be in that spot, both of the PC's screens move together past the Mac's other displays.
- The mouse and keyboard work on both of the PC's screens while that PC has them. **F9** on either
  asks for them; **F3** on either switches the PC's mouse and keyboard on or off for both. Typing
  goes to the window in front on the screen you last clicked.
- **F10** again closes the second screen (its windows come to the Mac's screen). The PC remembers
  F10: next time the second screen opens by itself once the Mac shows the PC's screen. Unplug the
  monitor and it closes; plug it in again and it comes back.
- **F6** on the second monitor lists the Mac's screens to show there (if the Mac lets that PC
  watch); the list of Macs is on the first. **Esc** on either quits.
- On the Mac, *Stop this screen* on either of them stops that PC: both of its screens go, as both
  belong to it. The Mac's settings for that PC (Paired PCs) cover both.
- It needs this version of the Mac app with **A screen for each PC**. Otherwise F10 says why
  ("… does not show a second screen for this PC") and nothing else changes. When the Mac's user
  switches to **One PC at a time**, the second screen closes and the first stays.

**One PC at a time** (as before):
- While one PC shows the display, another one that connects waits and says "… is showing on
  ‘…’. Press Enter to move the display here." **Enter** moves it; the first PC then offers
  **Enter** to bring it back, and the Mac shows a notice with *Move back*.
- When the PC that shows the display drops off (it sleeps, its Wi-Fi drops, the Mac sleeps), the
  Mac keeps the display for it for 30 seconds, so it comes back there. Enter on another PC takes
  it at once.

Both ways:
- **What each PC may do:** on the Mac, **Paired PCs (N) → Paired PCs…** lists every paired PC.
  For each you choose: the mouse and keyboard (F9 takes them, F9 asks me first, or never:
  view only), the clipboard, whether it may watch other screens, whether it
  connects on its own or you are asked (*Allow* / *Not now*), and whether you are asked before
  it takes the display. You can also rename it and see when it last connected. When a PC
  connects, the Mac says which one and what it may do.
- A receiver older than this version gets a screen too, at the size chosen in the Mac's Settings. While
  another PC has the mouse and keyboard it says "view only". One from before the D4 version
  cannot wait: it keeps reconnecting until a screen is free.

## Removing a device

**A PC, on the Mac:** **Paired PCs (N) → Paired PCs…**, then **Forget…** next to it. A connected
PC is disconnected at once, and a current receiver forgets that Mac too. To use it again, it
must pair again (after **Pair a new PC…**).

**A Mac, on the PC:** in the list of Macs, highlight it and press **Delete**, or press **F8**
for every paired Mac and **Delete** there. The PC asks first. A Mac on this network is told to
remove the PC as well; one that is not (or has an older app) says so: forget the PC there too.

**A lost or stolen device:** forget it on the other side as above: from then on its pairing
key is worth nothing. A lost PC's keys are protected by its Windows login; on a lost Mac, by
FileVault.

**Who connected and when:** each side keeps a short record of security events — pairing opened
and closed, paired, refused, forgotten, the display moved. On the Mac: 🔍 → **Show Security
Events**. On the PC: `security.log` next to the .exe.

## Using it

- On the PC: **F6** goes back to the list of Macs (on a Mac that lets this PC watch other
  screens: first the list of that Mac's screens, F6 again for the Macs), **F7** changes the name
  Macs show for this PC, **F8** lists the paired Macs, **F9** asks for the Mac's mouse and keyboard
  while another PC has them, **F10** shows a second screen on the PC's second monitor (and closes
  it), **F11** switches between full screen and a window, **F2** shows the statistics, **Esc** asks
  whether to quit (Enter: yes; Esc again: no).
- On the Mac, Settings (⌘,) has this Mac's name and password as PCs use them, other networks, the
  picture's quality, the clipboard, and whether the Mac stays awake.
- **Extend or Mirror** (top of the Mac's window): each PC is one more screen, or every PC shows the
  same as the Mac's screen. It changes at once; the PCs stay connected.
- **Optimize for** (beside Mirror, and in System Settings → Displays, which follows it): **This
  Mac** — the PCs show the Mac's picture at the Mac's resolution, with bars when the shapes differ;
  **a PC** — the picture fills that PC's screen at its resolution, and the Mac's screen shows it
  with bars.
- **Resolution:** click the size beside a PC's screen in the Mac's window. *Same as the PC* keeps
  text as large as on the PC; a larger size gives more room. System Settings → Displays lists the
  same sizes. Windows stay where they are. Mirrored, the menu sets the resolution of the screen
  that leads (*Optimize for*): the PC's, or the Mac's own (*· this Mac's*).
- **Renaming:** this Mac's name: Settings → Name. A PC's name on the Mac: the ⋯ beside its screen →
  **Rename…** (or PCs → Paired PCs…). The name a PC calls itself: **F7** on that PC.
- **The Dock** comes to a PC's screen (also over a full-screen app) when you move the pointer to
  its bottom and leave it there a moment, as on the Mac. The picture pauses for that moment.
- If a Mac no longer accepts this PC, the PC asks "Pair again?": **Enter** for yes, **F6** to
  choose another Mac. It never forgets a Mac by itself.
- **Quality** (the Mac's Settings) chooses Battery Saver, Balanced or High. High streams 120 frames a
  second if the PC's screen runs at 120 Hz.
- The PCs' screens are arranged like any monitor: System Settings → Displays.

## For the smoothest picture

- Use 5 GHz Wi-Fi, close to the router, or a cable on one of the two machines.
- On the Mac, while you use it: set AirDrop to **No One** and turn off **Handoff** (System
  Settings → General → AirDrop & Handoff). Both make the Wi-Fi pause about once a second.

## If something does not work

- **The PC does not find the Mac:** both must be on the same network, and not a guest Wi-Fi. The
  Mac app must show "Listening". Windows' network must be set to *Private*.
- **The PC connected to the wrong Mac:** press **F6** and choose the right one.
- **No picture:** click **Start** on the Mac. Screen Recording must be allowed (step 3 above),
  and the app reopened afterwards.
- **The mouse does nothing on the Mac:** allow Accessibility (step 3 above).
- **To report a problem**, send these two files:
  - the PC's `receiver.log`, in the folder with the .exe;
  - the Mac's `sender.log` (in the app's menu: 🔍 → Show Log).

  Neither contains keys, codes, keystrokes or clipboard text. More in
  [TROUBLESHOOTING.md](TROUBLESHOOTING.md).
