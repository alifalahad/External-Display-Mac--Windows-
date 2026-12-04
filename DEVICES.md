# Devices — choosing, pairing and trusting, with several Macs and PCs

Version 0.1.0 works well with one Mac and one PC. With two Macs, two PCs, or a friend's
devices on the same network, it gets confusing, and other devices on the network can disturb
it. (They cannot see the screen or control the Mac: that needs pairing.) This file fixes both,
as steps to give one at a time, **before** [ROADMAP.md](ROADMAP.md):

```text
Start D1
```

| You write | What happens |
|---|---|
| `Start D3` | I do step D3, then stop and explain |
| `Continue D3` | the step was too large for one session: I carry on |
| `D3 failed: …` plus what you saw and the logs | I debug that failure, without rewriting |

---

## What happens today

Checked in the code of version 0.1.0. "Mac list" means the *Choose a Mac* screen on the PC.

| # | Situation | What happens today | Fixed in |
|---|---|---|---|
| 1 | Two Macs run the app, and the PC used one of them last time | The PC connects to the last-used Mac at once. There is no way to choose the other one | D1 (done) |
| 2 | Two Macs, neither used before | A text list appears. Only the number keys 1–9 work: no arrow keys, no mouse, no tenth Mac | D1 (done) |
| 3 | A Mac quits the app | It stays in the Mac list. Choosing it connects to nothing | D1 (done) |
| 4 | You chose the wrong Mac, or the Mac user clicked Reject | No way back: the PC keeps trying, or says "restart the receiver" | D1 (done) |
| 5 | Two Macs have the same name ("MacBook Air") | The list shows only the computer's name and address, so they can only be told apart by the address | D2 (done) |
| 6 | The PC is paired with Mac A, then pairs with Mac B | The PC keeps **one** pairing. B's replaces A's, so going back to A needs the code again, at every switch | D3 (done) |
| 7 | A device pretends to be your Mac and answers "I don't know you" | The PC **deletes its pairing** and asks for a code again. The pretender sees and controls nothing, but can do this as often as it likes | D3 (done) |
| 8 | A PC is showing the display, and any other device opens a connection to the Mac (a second PC choosing this Mac by mistake is enough) | The Mac **drops the PC that was showing**, before it knows who the newcomer is | D4 (done) |
| 9 | Any device on the network connects to the Mac | A pairing request pops up on the Mac, with a name that device chose itself. It can do so again and again | D5 (done) |
| 10 | You click *Forget* for a PC on the Mac while it is connected | It stays connected until it disconnects by itself | D6 (done) |
| 11 | You want to see or remove the PC's pairings | The PC has no list. Removing one means deleting a file by hand | D3 (done: "paired" in the list, Delete forgets), D6 (done: F8 lists them) |
| 12 | A paired PC should only show the picture | Every paired PC may use the Mac's mouse, keyboard and clipboard. There is no "view only" | D6 (done) |
| 13 | The network blocks discovery (many office and guest networks, Windows networks set to *Public*) | The PC finds nothing. The only way is to start it from a terminal with the Mac's address | D7 (done) |
| 14 | The app is started twice on one machine (the Xcode build and the installed app) | The copies fight over the same port or connection and keep retrying. At most a cryptic network error shows it | D8 (done) |

## How it should work when the steps are done

- **Two Macs and two PCs in one room.** Each PC shows a clear list, for example
  "Alif's MacBook Air — paired, last used". Arrow keys, Enter, the mouse or a number choose. One key
  (F6) comes back to the list from anywhere.
- **A PC paired with two Macs** switches between them without typing a code again.
- **A PC that shows the display keeps it.** Nobody can push it out by connecting. Moving the
  display to another PC takes a deliberate key press there, or a click on the Mac.
- **Strangers get no reaction from the Mac.** A pairing request only appears after you click
  *Pair a new PC* on the Mac.
- **Each side has a list of its trusted devices,** with names you chose. *Forget* works at once.
  For each PC you decide whether it may control the Mac or only show the picture.
- **Where discovery is blocked,** typing the Mac's address in the PC's window works.

---

## Rules for every step

The rules of [ROADMAP.md](ROADMAP.md#rules-for-every-step) apply: inspect first, verify every
API, no new libraries without asking, tests and docs in the same step, then stop, explain, and
give the git and build commands. I never commit or push. On top of those:

1. **Security never gets weaker.** Each step says what a device on the same network can do
   before and after. A step that touches the handshake keeps the shared Mac/Windows test vectors
   and adds new ones.
2. **No silent downgrade.** Everything new in the handshake is covered by the transcript hash on
   both sides. If someone in the middle removes or changes it, the handshake fails.
3. **Version 0.1.0 keeps working.** A new PC with an old Mac, and an old PC with a new Mac, still
   connect and pair. The new features are simply off, or the app says "update both".
4. **Existing pairings survive every update.** Each change of a storage format comes with a
   tested migration.
5. **Nothing is deleted on the word of an unproven device.** Pairings, names and settings change
   only after authentication or by the user's own action.
6. **No dead ends on screen.** Every card names the device and says which key continues or goes
   back. No IDs, keys or codes in the logs; IDs are shortened where they must appear.
7. **Tests with several devices.** Rules are pure functions with unit tests. The loopback test
   gets runs with two pretend Macs and two receivers. Each step lists what only real devices can
   check.

---

## Overview

| # | Step | Status | What you get | Effort | To test it you need |
|---|---|---|---|---|---|
| D1 | Choose a Mac: a real list on the PC | **done here, to test on the PC** | pick any Mac with keys or mouse; F6 comes back | S–M | 1 Mac, 1 PC, pretend Macs (below) |
| D2 | Names and identities | **done here, to test on the Mac and the PC** | names you choose; the same Mac is recognised for sure | M | 1 Mac, 1 PC |
| D3 | The PC remembers every Mac it paired with | **done here, to test on the PC** | switch Macs without a code; forget one Mac only | M | 1 Mac (plus a second copy of the app), 1 PC |
| D4 | A connected PC cannot be pushed out | **done here, to test on the Mac and 2 PCs** | no interruptions; moving the display is deliberate | M–L | 1 Mac, 2 PCs |
| D5 | Pairing only when you ask for it | **done here, to test on the Mac and 2 PCs** | no pairing pop-ups from strangers | M | 1 Mac, 2 PCs |
| D6 | Manage devices and what each may do | **done here, to test on the Mac and 2 PCs** | lists, rename, forget at once, view-only PCs | M | 1 Mac, 2 PCs |
| D7 | When the PC cannot find the Mac | **done here, to test on the Mac and the PC** | type the address; faster reconnects | M | 1 Mac, 1 PC |
| D8 | Two of everything: reliability | **done here, to test with 2 PCs and your friend's Mac and PC** | no surprises with several devices | M | 2 PCs; your friend's Mac and PC |
| D9 | Security review, attack tests, the guide | **done here, to look at on the Mac and the PC** | the threat table, each row tested or stated | S–M | — |

Effort: S = one session, M = a few sessions, L = several sessions.

---

## D1 — Choose a Mac: a real list on the PC

**Status: done here, to test on the PC.** What was built:
- `Discovery/MdnsMessage` reads every record of every mDNS answer (hostile input checked:
  compression loops, truncation, odd lengths). `Discovery/ServiceTable` keeps the list: Macs
  appear, move, say goodbye (gone at once) or go silent (gone after 10 s). The PC asks every 3 s.
- `App/MacChooser` holds the rules of the list (order, highlight, choosing by itself), and the
  status card draws it as rows: number, name, address, "last used". Keys, mouse, wheel and F6
  reach it through one queue in the window, in the order they were pressed.
- F6 ends the session from any phase and shows the list. A rejection on the Mac, a cancelled
  code or a receiver that gave up also lead back to it, with the reason on the card.
- Found on the way and fixed: F6 (and quitting) while the PC waits for a Mac that does not answer
  froze the window for up to 3 s (now about 10 ms); the search for a Mac's new address could not
  be stopped (now within 100 ms); with an address on the command line, a lost connection could
  switch to any other Mac found on the network (now it keeps to that address); MSVC read the
  sources in the PC's code page, which garbled "·", "—" and "é" in a few texts (now `/utf-8`).
- Tests: `DiscoveryTests` (new, 40 checks, with answers recorded from macOS); `AppLogicTests`
  171 checks (was 119); a check under Wine with two pretend Macs from `dns-sd`: both appear about
  1 s after they start, and each leaves within half a second of quitting.

**Prompt:** `Start D1` — and say what you saw when it went wrong. If you still have the PC's
`receiver.log` from then, attach it.

**Why.** Rows 1–4 above. This is the difficulty you reported, and it needs no change to the Mac
app or the protocol.

**Build** (Windows receiver).
- **A list you can use:** ↑ / ↓ and Enter, a mouse click, and the numbers as before. Each row
  shows the name, the address and "last used". More than nine Macs scroll.
- **A steady order:** the last-used Mac first, then by name. When Macs appear or leave while the
  list is open, the highlight stays on the same Mac.
- **Every Mac in every answer.** One mDNS answer can name several Macs, ports and addresses.
  Today only the last name, address and port in a packet are kept
  (`ServiceDiscovery.cpp`, `parseMDNSResponse`). Separate Macs answer separately, so this hits
  when one device answers for several: pretend Macs on one machine, or a sleep proxy (an Apple
  TV or AirPort answering for a sleeping Mac). From D2 on the announced port is used too, and
  must belong to the right Mac.
- **Macs that quit leave the list** within about 10 s. Use the lifetime (TTL) and the goodbye
  message that mDNS provides, plus the repeated query. Today the TTL is skipped and nothing is
  ever removed (`ServiceDiscovery.cpp`, `MacFinder.cpp`).
- **Connecting without asking:**
  - one Mac found → connect after the short settle time, as today;
  - several found, and the last-used one is among them → it is highlighted with a countdown:
    "Connecting to … in 3 s — press any key to choose";
  - several found, none used before → wait for the choice.
- **F6 — choose another Mac,** from any state: connecting, pairing, waiting, streaming. The
  footer shows it. When a Mac does not answer for ~10 s, the card offers it. "Rejected on the
  Mac" also leads back to the list (today: "restart the receiver").
- A number typed during a session must not choose a Mac later (today the last digit key is
  remembered until the list reads it).
- An address on the command line skips the list, as today. (`--bench` does not change how the
  Mac is found: it records from the first frame of whichever Mac is chosen.)

**Done when.**
- With two Macs announced, either can be chosen by keyboard or mouse, and F6 returns to the list
  from every state.
- A Mac that quits disappears within 10 s.
- `AppLogicTests` cover the rules: one Mac; several, with and without a last-used one; the
  countdown and cancelling it; a Mac leaving while highlighted; more than nine; the stale
  number key.
- The mDNS parser has its own tests, with recorded answers: several Macs in one packet, a Mac
  with two addresses, a goodbye, and damaged packets.

**You test.** With pretend Macs ([below](#testing-with-what-you-have)): choose each, go back
with F6, stop one and watch it leave the list.

---

## D2 — Names and identities for every device

**Status: done here, to test on the Mac and the PC.** What was built:
- **Mac:** a random ID created once (`identity.json` next to the pairings) and "Name shown on
  PCs": click the Mac's name in the bar under the preview. The name is announced at once: as the
  Bonjour service name, and in a TXT record with the ID and versions. A pairing request shows the
  PC's address; a paired PC that was renamed is listed under its new name after it
  authenticated; two paired PCs with the same name get a short tag in *Forget*.
- **PC:** reads the TXT record (hostile values cleaned or dropped) and connects to the announced
  port. The list shows the chosen names, tags two Macs with the same name with the start of their
  IDs, and remembers the Mac used last by its ID (`last_mac_id=` in `receiver-settings.txt`), so
  renaming it changes nothing. Two answers claiming that ID are both shown and neither is chosen
  by itself. **F7** sets "Name shown on Macs" (`pc_name=`). The code prompt names the Mac.
  `pairing.dat` stores the Mac's ID and name (a 0.1.0 file still opens, and a 0.1.0 receiver
  still opens the new one).
- **The handshake:** HELLO gets an extension; KEY_EXCHANGE gets a flag and the Mac's ID and name,
  covered by the transcript hash. Comparison done: appending to KEY_EXCHANGE is what a 0.1.0 app
  survives (a 0.1.0 Mac hashes only the first 162 bytes of HELLO, a 0.1.0 PC hashes 73 bytes of
  KEY_EXCHANGE and gets no records). A new message after PAIR_ACCEPT would come too late: from D3
  on the PC must know which Mac it talks to before it picks a pairing key. Details:
  [PROTOCOL.md](docs/PROTOCOL.md#handshake-extensions).
- **A second copy of the Mac app:** `tools/second-mac.sh` (its own ID, name, port 9886, data
  folder and log). `ExternalDisplayReceiver.exe <address>:<port>` reaches it without discovery.
- Found on the way and fixed: a forced reconnect (after a refused code, after sleep) could wait
  until the connection timed out, when the other side closed with FIN; the PC's name in HELLO
  could be cut inside a character and was the upper-case NetBIOS name; saving the last-used Mac
  rewrote `receiver-settings.txt` and would have dropped other settings.
- Tests: the Mac 73 (8 new); Windows `IdentityTests` (new, 57 checks), `DiscoveryTests` 60 (a
  recorded answer with a TXT record), `AppLogicTests` 190, `SecureChannelTests` 85. The extended
  handshake's bytes, transcript hash, code and keys were computed independently and agree on
  both sides. Loopback: the Mac's ID and name verified in every session; through a proxy, a changed
  ID, a stripped identity and a stripped HELLO all fail; a 0.1.0 Mac with a new PC and a 0.1.0 PC
  with a new Mac pair and reconnect (built from git, commit 67fa29b).

**Prompt:** `Start D2`

**Why.** A Mac is known only by its network name: the computer's name. Two Macs can share it, it
changes when the computer is renamed, and any device on the network can copy it. The PC stores
the paired Mac as "Mac at 192.168.1.5". Every later step needs to know *which* Mac and *which* PC.

**Build.**
- **A Mac ID:** random, created once, stored with the Mac's pairings. Not secret.
- **Names you choose:** "Name shown on PCs" in the Mac app and "Name shown on Macs" in the
  receiver. Both default to the computer's name. The PC's name already travels in HELLO.
- **Announce it:** the Mac's Bonjour TXT record carries the ID, the name, and the app and
  protocol versions. The PC's discovery reads the TXT record (today it skips it) and uses the
  announced port (today the port is a constant).
- **Prove it:** the Mac's ID and name are also sent inside the handshake, covered by the
  transcript hash. What discovery said is only a hint for the list: a device that lies there
  gets a failed handshake and nothing else.
  - Know before designing: KEY_EXCHANGE has 7 spare bytes (too few for an ID) and HELLO has none.
    Check what each side does with a longer payload, and that both hash exactly the same bytes.
    Compare "append to KEY_EXCHANGE" with "a new message", and take the one a 0.1.0 app survives.
- **Show it:** the Mac list, the pairing request on the Mac (with the PC's address) and the code
  prompt on the PC use these names. Two devices with the same name get a short tag.
- **A second copy of the Mac app for testing,** on the same Mac: its own ID, name, ports and
  data folder, started with one command. With it, "two Macs" can be tested on one.

**Done when.**
- Renaming the computer, or a second Mac with the same name, confuses neither the list nor "last
  used".
- A 0.1.0 Mac still appears and connects (by its network name); a 0.1.0 PC still connects to
  the new Mac.
- Tests: TXT parsing with hostile input (too long, missing, repeated keys, bad UTF-8); the new
  bytes checked on both sides against shared vectors; a loopback run where the ID is changed in
  transit and the handshake fails.

---

## D3 — The PC remembers every Mac it has paired with

**Status: done here, to test on the PC.** What was built (Windows receiver; the Mac app is
unchanged):
- **`pairings.dat`:** one record per Mac (name, ID, key, the device ID used with it, paired and
  last used, service name), versioned (`EXDP-PAIRINGS 1`), sealed with DPAPI, written beside and
  swapped in. A newer version's file is left alone. Damaged records are skipped, the rest kept.
- **The update:** 0.1.0's or D2's `pairing.dat` becomes the first record (the file stays, for
  going back). It is shown as paired for the Mac used last and attached to the first Mac that
  authenticates with it. Nobody pairs again.
- **The choice:** (a) a device ID per Mac, in a light form. The main ID goes to every Mac; only a
  Mac paired again gets its own. It works with 0.1.0 Macs and needs no change on the Mac. The
  comparison is in [PROTOCOL.md](docs/PROTOCOL.md#device-ids-and-which-key-for-which-mac-devicesmd-d3).
- **Rule 5:** "unknown device", a Mac asking to pair although the PC holds its key, or a Mac that
  knows the PC while the PC has no key for it now lead to the card "… no longer recognises this
  PC. Pair again? Enter = yes · F6 = choose another Mac". When the Mac asks for a new pairing,
  KEY_REVEAL is held back until the user agrees, so the Mac shows nothing before that. The old key
  goes only when the new pairing succeeds or the user forgets the Mac.
- **The list:** "paired" or "new" on every Mac, paired Macs first. The countdown runs only for a
  paired Mac used last; nothing connects by itself to a new Mac while a paired one is listed.
  **Delete** on a paired Mac asks "Forget …? Enter = forget".
- Tests: `PairingTests` (new, 54 checks: the store, damaged and newer files, 50 Macs, the
  update, device IDs, every decision, never back to the old device ID while pairing again); `SecureChannelTests` 100 (pairings.dat sealed with DPAPI
  and read back, 0.1.0's sealed file brought over, a damaged file); `AppLogicTests` 204. Loopback:
  two pretend Macs with different keys, A → B → A without a code; a pretend Mac with A's ID and no
  key, then with a wrong key: no code, no session, A's record untouched; B forgotten, A still
  paired; A forgets the PC: asked, a new code. The update: a 0.1.0 receiver pairs, today's
  receiver in the same folder connects without a code.

**Prompt:** `Start D3`

**Why.** Rows 6, 7 and 11. The PC keeps a single pairing (`pairing.dat`), and it deletes that
pairing whenever a Mac, or something pretending to be one, says "unknown device".

**Build** (mostly the Windows receiver).
- **One record per Mac ID:** name, key (DPAPI-protected, as today), date paired, last used. The
  file format has a version number.
- **Migration:** the existing pairing is kept and attached to the first Mac that authenticates
  with it. Nobody pairs again because of the update.
- **The right key for the right Mac.** Today "pair again" works by giving the PC a new device ID.
  With several Macs that would break the pairings with the others. Compare two designs and write
  down the choice in [docs/PROTOCOL.md](docs/PROTOCOL.md):
  - (a) a separate device ID for each Mac the PC pairs with;
  - (b) one device ID, plus an explicit "I hold no key for you" signal.

  Facts to weigh: HELLO has no spare bytes; a typed address gives no Mac ID before HELLO; a 0.1.0
  Mac decides "paired or new" from the device ID alone.
- **A pairing is never deleted on an unproven word** (rule 5). When a Mac says "unknown device", or
  asks to pair although the PC holds a key for it, the PC keeps the record and asks:
  "… no longer recognises this PC. Pair again? Enter = yes, F6 = choose another Mac." The old key
  goes only when a new pairing succeeds, or when you forget the Mac yourself.
- **The Mac list shows "paired" or "new".** Paired Macs come first. The PC never connects on its
  own to a Mac it has not paired with while a paired one is there.
- **Forget a Mac** from the list (Delete key, then confirm). The full device window comes in D6.

**Done when.**
- Paired with A and B: switching A → B → A with F6 never asks for a code.
- Forgetting B on the PC leaves A untouched. Forgetting the PC on Mac A removes only A's record
  on the PC, and only after you confirm.
- Updating from 0.1.0 keeps the pairing.
- Tests: the store (DPAPI round trip, migration, a damaged file, 50 Macs); loopback with two
  pretend Macs holding different keys; a pretend Mac with A's ID and no key is refused, and A's
  record is still there afterwards.

---

## D4 — A connected PC cannot be pushed out

**Status: done here, to test on the Mac and two PCs.** What was built (mostly the Mac app):
- **One handshake, session and heartbeat per connection** (`StreamSender`). One authenticated PC
  shows the display; only its input, clipboard, keyframe requests and feedback are taken.
  Nothing a connection does before it has proven who it is touches that PC.
- **`ConnectionPolicy`** (new, unit-tested): HELLO within 3 s, the handshake within 10 s (a
  pairing whose code is on screen: 120 s), handshake messages of at most 4 KB, 8 unproven
  connections at once (the oldest silent one makes room), one new PC pairing at a time (another
  one hears "busy" right after HELLO, before any code), and an address with 5 failed handshakes
  in a minute waits 30 s. After the proof: nobody shows →
  show; the same PC again → it replaces its old connection at once; another PC → it waits, or,
  before D4, "busy".
- **On the wire** ([PROTOCOL.md](docs/PROTOCOL.md#more-than-one-pc-devicesmd-d4)): DISPLAY_STATE
  (0x93: in use by …, moved to …, free) and TAKE_DISPLAY (0x94), both encrypted; HELLO feature
  bit 1 "this PC can wait"; PAIR_REJECT reason 5 "busy", which 0.1.0 to D3 receivers log and
  retry after their usual pause. An old receiver that is new to the Mac gets "busy" right after
  HELLO while another PC shows the display: no pairing request for a PC that could not wait.
- **The PC:** "… is showing on ‘Office PC’. Press Enter to move the display here.", "The display
  moved to ‘B’. Enter = bring it back.", "… is not showing on any PC. Press Enter to show it
  here." Enter counts only after the card has been up for 0.75 s, so a key typed for the Mac as
  the display leaves is not taken as "bring it back". The old picture is cleared. While another
  new PC pairs: "The Mac is busy pairing with another PC. Trying again…", no code prompt, until
  its turn.
- **The Mac:** a notice "The display moved from ‘A’ to ‘B’." with *Move back* (while A is still
  connected) and a close button; it goes after 20 s.
- Tests: `ConnectionPolicyTests` (9 tests: admission, 100 half-open connections then a real PC,
  the pause, deadlines, decisions, DISPLAY_STATE bytes); Windows `AppLogicTests` 214 (the three
  cards and "busy"), `NetworkTests` 116 (the Mac's bytes). Loopback `d4-handoff`: while A shows the display,
  an empty connection, random bytes, a HELLO of random bytes, an unknown PC (a second new PC
  meanwhile hears "busy", then gets its code once the first has gone), 100 half-open
  connections and B: the longest gap in A's frames was 24–27 ms in three runs (limit 100 ms); B
  connected through the 100 in 13–35 ms and waited; Enter on B, the Mac's Move back and Enter on
  A each moved the display within about 25 ms; A came back within about 40 ms after both kinds
  of drop. `d4-old-busy`: a 0.1.0 receiver was turned away as busy 3 times in 7 s, retried each
  time and was never shown, while A's longest gap stayed under 100 ms (22–71 ms in three runs).
- **As fast as before** (`d4-reconnect`, 13 rounds each against this Mac and the Mac of D3): a
  drop the Mac sees, 26 ms median (before: 32 ms); a new connection while the old one still
  looks alive, 22 ms (before: 25 ms). The Mac of D3 failed 2 of those 13 rounds: its single
  receive loop could read the new connection while a message of the old one was being handled,
  and the bytes came out mixed ("Malformed HELLO extension"). Every connection now has its own
  receive loop.

**Prompt:** `Start D4`

**Why.** Row 8. The Mac drops its current receiver for *any* new connection, before any proof
(`StreamSender.swift`, `newConnectionHandler`). That was meant for a PC that reconnects after a
Wi-Fi drop. In a room with two PCs it interrupts the picture, and anyone on the network can do it
on purpose.

**Build** (mostly the Mac app).
- **Proof first.** The current session stays until a newcomer has authenticated. Each connection
  gets its own handshake state. Today there is one connection, one handshake and one session for
  the whole app.
- **Then, by who it is:**
  - *the same PC again* (after a network drop) → the new connection replaces the old one, as
    fast as today;
  - *another paired PC* → the current PC keeps the display. The newcomer shows: "… is showing on
    'Office PC'. Press Enter to move the display here." Moving happens only on that key press. The
    Mac shows a short notice with *Move back*;
  - *an unknown device* → never disturbs the session (its pairing is D5).
- **Limits against strangers keeping the Mac busy:** a handshake must finish within about 10 s;
  only a few unproven connections at a time; a short pause for an address after repeated
  failures. Today nothing limits how long a handshake may take.
- **On the wire:** "in use by …" and "move the display here" are new messages, sent only after
  authentication. A 0.1.0 PC that meets a busy Mac is turned away in a way it already
  understands, and retries quietly.

**Done when.**
- While PC A shows the display, none of these interrupts it: an empty connection, random bytes,
  an unknown PC, a paired PC B. The loopback test checks each: no gap over 100 ms in A's
  frames.
- B gets the display only after Enter. A then shows "The display moved to 'B'. Enter = bring
  it back."
- A reconnects after a network drop as fast as today.
- 100 half-open connections do not stop a real PC from connecting.

**Note.** This is also the base for showing on two PCs at once ([SCREENS.md](SCREENS.md), which
replaces ROADMAP.md R19).

---

## D5 — Pairing only when you ask for it

**Status: done here, to test on the Mac and two PCs.** What was built (mostly the Mac app):
- **`PairingWindow`** (new, unit-tested): closed until *Pair a new PC…* opens it for 2 minutes;
  on a Mac with no PC paired, open until the first PC pairs (so the first pairing is as before).
  It closes when a PC is paired, after 5 failed attempts (a wrong code, a timeout, a dropped
  connection, *Not my PC*), when the time is up, or by the user. A pairing already on screen may
  finish after the time is up.
- **`PairingQueue`** (new, unit-tested): one pairing at a time, in order of arrival. A new PC
  that comes while another pairs hears "busy" and comes back every 2 s; the Mac keeps its place
  for 12 s between visits, at most 4 wait.
- **Decided at HELLO**, before any code exists: outside pairing time the Mac answers PAIR_REJECT
  6 "pairing closed" ([PROTOCOL.md](docs/PROTOCOL.md#pairing-only-when-you-ask-for-it-devicesmd-d5))
  and shows only a quiet line, "An unknown PC ('…' at 192.168.1.7) tried to connect." Known PCs
  are not affected.
- **The PC:** "Pairing is closed on …" / "Click Pair a new PC in the Mac app, then press Enter."
  It tries nothing on its own until Enter (F6 goes back to the list). Older receivers do not
  know reason 6: they retry quietly every few seconds and pair as soon as pairing opens.
- **The Mac:** *Pair a new PC…* (and *Pairing open*, which closes it) in the bar under the
  preview and in the Paired PCs menu; a line with the time left and what to do on the PC; the
  quiet line for unknown PCs; a warning when 5 failed attempts closed pairing. The request card
  shows the PC's name and address, the code in large digits, what to do, *Pair* and
  *Not my PC*. The *Pair* click stays ([SECURITY.md](docs/SECURITY.md)).
- Tests: `PairingWindowTests` (13 tests: closed until opened, 2 minutes, open until paired on a
  fresh Mac, closed by a pairing, by five failed attempts and by the user, opened afresh; the
  queue in order of arrival, also when a later PC comes back first, a PC that does not come back
  loses its place, at most 4 wait); Windows `AppLogicTests` 218 (the "Pairing is closed" card).
  Loopback `d5-pairing` on a fresh Mac: the first PC paired without a click; then an unknown PC
  got no request (the Mac wrote no code), made no attempt of its own in 3 s, and was closed out
  again on an early Enter; after *Pair a new PC…* its Enter paired it. Two unknown PCs at once:
  one request at a time, the second told "busy" until *Not my PC* turned the first down, then
  its own request 2.1 s later; the first one's code was refused for it. Five wrong codes closed
  pairing, and so did its time; the PC showing the display never paused more than 32 ms.
  `d5-old-closed`: a 0.1.0 receiver was told "pairing closed" three times, retried quietly and
  paired once pairing opened. Every other loopback run opens pairing at its start.

**Prompt:** `Start D5`

**Why.** Row 9. Any device that connects makes a pairing request appear on the Mac, with a name it
chose itself, as often as it likes. A request you did not expect is how a wrong device gets
approved.

**Build.**
- **"Pair a new PC…" on the Mac** opens pairing for 2 minutes, or until one PC is paired. Only
  then do unknown devices get a request.
- **Outside that time** an unknown device is told "pairing is closed", and the PC shows: "Click
  *Pair a new PC* in the Mac app, then press Enter." The Mac shows no dialog, only a quiet line:
  "An unknown PC ('…' at 192.168.1.7) tried to connect."
- **The first start** (no paired PC yet) opens pairing by itself, so the first pairing stays as
  simple as today.
- **Limits:** five failed attempts close pairing. Several unknown PCs at once queue up: one
  request at a time, each with its own code.
- **A clearer request:** the PC's name and address, the code in large digits, what to do, and a
  *Not my PC* button.
- **The final *Pair* click stays,** unless a design with the same protection is shown.
  [docs/SECURITY.md](docs/SECURITY.md) explains why the code and the click both exist.

**Done when.**
- Outside pairing time, an unknown device causes no dialog and cannot start a pairing.
- Inside it, pairing works as today. It closes after 2 minutes, or after five bad attempts.
- Two unknown PCs at once get two requests in order, and neither can confirm the other's code.
- The loopback test covers each of these.

---

## D6 — Manage devices, and what each one may do

**Status: done here, to test on the Mac and two PCs.** What was built:
- **Mac: the Paired PCs window** (*Paired PCs (N) → Paired PCs…*): every PC with its name
  (*Rename…*: the Mac's own name for it; empty = the PC's), when it was paired and last
  connected, whether it is connected now (showing the display, or waiting for you), and four
  checkboxes: *Mouse and keyboard* (off: view only), *Clipboard*, *Connects on its own* (off:
  the Mac asks each time), *Ask before it takes the display*. *Forget…* disconnects it at once.
  Changes apply at once, also to a PC that is connected.
- **Stored with the pairing** (`DevicePermissions` in `pairings-v2.json`). Pairings from before
  D6 load with today's behaviour (all allowed, connects on its own); an older app still reads
  the file.
- **Enforced on the Mac:** input and clipboard from a PC that may not send them are dropped and
  counted, whatever the PC claims, and no clipboard is sent to it. "Ask each time": after its
  proof the PC is held with nothing allowed while the Mac asks *Allow* / *Not now* (2 minutes;
  a reconnect within a minute is not asked again). "Ask before it takes the display": *Move it*
  / *Keep it* (60 s).
- **On the wire** ([PROTOCOL.md](docs/PROTOCOL.md#what-each-pc-may-do-devicesmd-d6)):
  PERMISSIONS, ACCESS, FORGOTTEN and DISPLAY_STATE 4–5, all encrypted, for PCs that announce
  HELLO feature bit 2; feature bit 3 makes a connection a *goodbye*. A PC before D6 is held or
  turned away without being told, and not asked again for 2 minutes after a *Not now*.
- **You see who connects:** a line in the Mac's window and a macOS notification (when the app
  runs as an app): "‘Office PC’ connected: mouse and keyboard, clipboard." Not repeated for a
  reconnect after a network drop. The status line says "view only" for such a PC.
- **The PC:** "View only: … does not take this PC's mouse and keyboard." over the picture (F3 does
  nothing then; its clipboard stays home); "Waiting for …", "… did not allow this PC" (Enter
  asks again), "Asking …" / "… kept the display on ‘…’", "… removed this PC. Pair again?" (it
  forgot that Mac too, on the Mac's proven word). **F8** in the list: *Paired Macs*, every Mac
  with when it was last used and whether it is on this network; *Delete* forgets it, and a Mac
  on the network is told (a goodbye) so its list stays tidy.
- Tests: `DeviceRightsTests` (8 tests: the file of D5 loads with today's behaviour, an older
  app still reads the new one, permissions, names and the last connection survive a restart,
  renaming back, pairing again keeps them, the message bytes); Windows `AppLogicTests` 234
  (the new cards, last used, the view-only notice), `NetworkTests` 124 and `IdentityTests` 58
  (the Mac's bytes and feature bits). Loopback `d6-rights`: a PC's 5 clicks and its clipboard
  arrive; made view only, its 10 clicks and 3 clipboard messages are dropped and counted and
  nothing arrives; allowed again, they do. "Ask each time": it waits, *Not now*, it waits for
  Enter, *Allow*. "Ask before the display": kept, then moved. Forgotten on the Mac: told and
  disconnected after about 200 ms, and its own list is empty. A PC that forgets the Mac: the
  Mac removes it. The notice names the PC and what it may do. `d6-restart`: both apps started
  again, both lists as left, the renamed PC view only at once, a forgotten PC gets no pairing.

**Prompt:** `Start D6`

**Why.** Rows 10–12. Trust is all or nothing today, and removing it is slow on the Mac and
manual on the PC.

**Build.**
- **Mac: a "Paired PCs" window.** For each PC: its name (you can rename it), the date paired,
  last connected, connected now. And per PC:
  - *May use the mouse and keyboard* — off means view only. The Mac itself ignores that PC's
    input, and the PC shows "view only";
  - *Share the clipboard*;
  - *Connect on its own*, or ask me each time;
  - *Ask me before it takes the display* (from D4);
  - *Forget* — disconnects at once. The PC shows "… removed this PC. Pair again?"
- **PC: a "Paired Macs" window:** name, last used, forget. If the Mac is reachable it is told,
  so its own list stays tidy.
- **You always see who is connected.** The Mac shows a notification when a PC connects, and the
  window names the PC and what it may do. A connection you did not start gets noticed.
- The permissions are stored with the pairing. Pairings made before this step get today's
  behaviour (control and clipboard allowed).

**Done when.**
- From a view-only PC, clicks, keys and clipboard have no effect on the Mac. The loopback test
  sends such messages and checks that the Mac drops and counts them.
- *Forget* disconnects within a second.
- Both lists are right after a restart of either app.

---

## D7 — When the PC cannot find the Mac

**Status: done here, to test on the Mac and the PC (and on the networks below).** What was built:
- **A: "Type the Mac's address"** in the list and while searching: IPv4 or `name.local`, with an
  optional port (`MacAddress`, unit-tested). The Mac's window shows what to type under "If the PC
  cannot find this Mac": its IPv4 addresses and its Bonjour name (with the port of a second
  copy). A name works on the command line too.
- **Remembered addresses:** each paired Mac keeps where it answered *after it proved who it is*
  (at most four, the newest first, with its port; new lines in `pairings.dat` that older receivers
  skip). A paired Mac that discovery has not found is listed with them ("last known address"),
  so the Mac used last is tried at once while discovery runs, and every reconnect tries them too.
  Nothing connects in the background: a Mac before D4 would drop its current PC for that.
- **Every address of a Mac:** all the addresses it announces, and the remembered ones, are tried
  at once, those in one of the PC's own networks first; the first that answers wins. Before, one
  address per Mac was kept, and one dead address meant a 3 s wait.
- **Exact help after 10 s** (`NetworkInfo`): no network; a network Windows treats as *Public*
  (named, and where to make it Private); a firewall rule that blocks the receiver (where to
  allow it); otherwise the hint that the network may block discovery, and to press A.
- Tests: `AppLogicTests` 273 (typed addresses and their mistakes, the PC's networks first,
  remembered addresses, a remembered Mac in the list, the help for each cause), `PairingTests`
  64 (addresses and port in the store, the file of D6 read as before, damaged values dropped),
  `LocalAddressesTests` (the Mac's line). Loopback `d7-address` (discovery is off in every
  run): a typed address pairs and streams and is remembered; the next start uses it without
  typing or a code; with an address that never answers listed first, the Mac was reached on the
  other in 11–15 ms (limit 3 s); a name is resolved.
- **Still to check by hand:** a PC on Ethernet with the Mac on Wi-Fi; a phone hotspot; a direct
  cable (both get 169.254.x.x addresses; the Mac shows its one last, and the PC counts it as a
  network).

**Prompt:** `Start D7`

**Why.** Row 13. Discovery uses multicast, which many networks and Windows' *Public* profile
block. Friends on such networks get "Looking for your Mac…" forever.

**Build.**
- **"Type the Mac's address…"** in the Mac list. The Mac's window shows its address under "If the
  PC cannot find this Mac". IPv4 and `name.local` are accepted, with an optional port.
- **Remembered addresses:** each paired Mac's last addresses are tried directly at start, while
  discovery runs. That also makes every reconnect faster.
- **Macs with Wi-Fi and Ethernet at once:** all their addresses are learned and tried, the one in
  the PC's own network first. Today one address per Mac is kept.
- **Exact help when nothing is found,** from what the PC can check itself: the network is set to
  *Public*, the firewall rule is missing, or there is no network. Each with where to change it.

**Done when.**
- With discovery blocked on the PC (a firewall rule for the test), pairing and streaming work
  through a typed address, and the next start reconnects without typing.
- A Mac with two addresses connects on the reachable one within 3 s.
- Checked by hand: PC on Ethernet with the Mac on Wi-Fi; a phone hotspot; a direct cable.

---

## D8 — Two of everything: reliability with several devices

**Status: done here, to test with two PCs and your friend's devices** (the checklist in
[TESTING.md](docs/TESTING.md#with-your-friend-two-macs-and-two-pcs)). What was built:
- **Started twice:** the Mac app holds a lock in its data folder, the receiver a mutex for the
  Windows session. A second start brings the first window to the front and ends before it
  writes anything; the test copy (`tools/second-mac.sh`) has its own folder and still runs.
- **Port taken:** the Mac listens on the next free port of ten when another program holds 9876
  (seen on every address and on a single one), names that program in its window and its log,
  announces the new port, and shows it in the address line. The PC's video port is exclusive
  now (before, another program could share UDP 9877 and take part of the video) and moves to the
  next free one; HELLO tells the Mac, as it always did.
- **Same names:** the Mac tags a PC whose name another paired PC has ("Office PC · 3f2a") in
  every notice, question, log line and message to other PCs, and the pairing request says when a
  paired PC has the name. The PC keeps the list's tag for the chosen Mac (cards, code prompt,
  log), tags F8's paired Macs, and says "another PC named ‘…’" for a PC named like itself.
- **At the same moment:** when the PC that shows the display loses its connection, the Mac keeps
  the display for it for 30 s (the clock stops while the Mac sleeps). Whoever is back first, it
  shows again there; the other waits ("‘PC A’ lost its connection", DISPLAY_STATE 6), and Enter
  still takes it. A PC whose user quits now says DISCONNECT, and nothing is kept.
- **Moving around:** the PC's list puts the Macs that answer on this network first and chooses
  among them; a remembered address from elsewhere never wins over a Mac that answers here (the
  remembered rows of D7 could have kept the PC on the home Mac at the office). If the Mac used
  last does not answer at its last addresses (discovery blocked), the next paired Mac is tried.
  The PC names the Mac it looks for in HELLO (a new record); another Mac at that address (DHCP
  gave the address away) answers "not this Mac" and shows nothing, and the PC also checks the ID
  in KEY_EXCHANGE, so it never pairs with or shows the wrong Mac.
- **Quiet waiting:** retries now vary by ±20 % (PCs that lost the Mac together do not come back
  together), and "busy" retries by 1.7–2.3 s. Measured: closed 1 attempt in 16 s, busy 4 in 10 s,
  a missing Mac 4–5 in 16 s, waiting for the display 0.
- **Tests:** the Mac 112 (`SeveralDevicesTests`, the wanted-Mac bytes shared with Windows);
  Windows 957 checks in 10 suites (`SystemTests` new, Windows only; `AppLogicTests` 301,
  `IdentityTests` 66). Loopback: `d8-ports`, and `d8-two-by-two`, which plays the whole sequence
  with two Macs and two PCs. The cases with the expected behaviour and the boxes for real
  devices: [TESTING.md](docs/TESTING.md#several-devices-devicesmd-d8).
- **Found on the way and fixed:** the remembered rows of D7 could keep the PC trying the home
  Mac at the office; a receiver that closed with unread data reset the connection, and the reset
  could make the Mac lose the last message (here DISCONNECT): the PC now closes cleanly and waits
  for the Mac's close, and the Mac reads a message that comes with the end of the stream; the
  loopback script stopped at a client that printed nothing and left its pretend Macs running.
  Under Wine only, the 32-bit receiver crashed now and then inside Wine's WoW64 layer while video
  arrived on the new exclusive socket (about 1 run in 12, never on a plain one, never on 64-bit):
  a 32-bit receiver under Wine binds its port plainly; Windows keeps it exclusive.
- **Still to check by hand:** activating the first window from a second start (macOS may keep
  the focus where it was; the window still comes to the front of the app); a real Mac's sleep;
  two real PCs waking; home and office; the friend's checklist.

**Prompt:** `Start D8`

**Why.** Row 14, and the cases nobody has run yet.

**Build and test.**
- **Started twice:** the second start brings the first window to the front and ends. The test
  copy from D2 is the exception.
- **Port taken by another program:** a clear message. The Mac announces the port it really got,
  and the PC uses it (since D2).
- **Same names:** two PCs or two Macs with the same computer name are told apart in every list,
  dialog and log.
- **At the same moment:** both PCs wake together; the Mac sleeps and wakes with two PCs
  waiting; a PC paired with two Macs finds both on.
- **Moving around:** a PC between home and office, with a different Mac in each.
- **Quiet waiting:** a PC that waits for a busy or closed Mac retries gently, without a storm.
- **A scripted loopback run "2 Macs × 2 PCs"** that plays the whole sequence.
- **With your friend:** your Mac and PC, and theirs, on one network, following a checklist.

**Done when.** [docs/TESTING.md](docs/TESTING.md) has the table of these cases, each with the
expected behaviour and either an automated test or a checked box from real devices.

---

## D9 — Security review, attack tests, and the guide

**Status: done here, to look at on the Mac and the PC** (the security events, and the boxes in
[TESTING.md](docs/TESTING.md#attacks-devicesmd-d9)). What was built:
- **The threat table** in [docs/SECURITY.md](docs/SECURITY.md#who-can-do-what-devicesmd-d9):
  16 kinds of attacker, from a listener on the network to someone holding the laptop, each with
  the most it can do, what stops more, and the test (or the stated limit, eight in all).
- **Attack tests:** loopback `d9-attacks` plays the rows against the real apps in one run while
  PC A shows the display (it may not stop for more than 100 ms; measured 25–82 ms): a
  recorded session (nothing readable, played again: nothing), strangers' messages out of turn,
  the address pause, a log flood, a forged goodbye, someone in the middle changing HELLO,
  PAIR_ACCEPT's flag, an encrypted message or adding plaintext, a forgotten PC's old key, a
  pretend Mac's FORGOTTEN and every refusal, made-up video packets. Then no log may contain the
  clipboard text, a code or a key. Unit tests: `AttackTests.swift` (6) and `SecurityTests.cpp`
  (156 checks, new).
- **Found and fixed:** PAIR_ACCEPT's "newly paired" byte is outside the Mac's proof, and the PC
  believed it: someone in between could make a PC replace its working key (the next connection
  needed a new code). The PC now goes by its own handshake. Messages out of turn before the proof
  were dropped one by one with a log line each (megabytes in 10 s); now the first one ends the
  connection. Logs grew without limit while the apps ran; now 5 MB, then `.1`. The Mac's memory
  for addresses and the PC's list of announced Macs are capped. KEY_REVEAL and PAIR_CONFIRM must
  be exactly their size; handshake messages at most 4 KB on the PC too; each side sends only the
  handshake in plaintext. And a race in the receiver, found by the attack test under Wine: at the
  end of a connection it closed the video socket while its video thread still read it. Windows
  may give that socket's number to the next socket opened, which the old thread then read: a
  second receiver in one process took the first one's picture. Now the video thread stops first
  (within its 100 ms receive timeout), then its socket closes.
- **The tests themselves:** a crash under Wine showed Wine's "client.exe has encountered a
  serious problem" dialog on the screen of whoever ran the tests; `run-loopback.sh` now turns it
  off (the crash goes to `client-*.err`). `d9-attacks` is not in the 32-bit default list: there
  Wine itself crashes in about half of the runs, inside its 32-bit layer (WoW64 on Rosetta), as
  in D8; `EXDP_MODES=d9-attacks` still runs it.
- **Names on the network:** decided not to offer "hide this Mac" now, with the reasons and what
  to do instead ([SECURITY.md](docs/SECURITY.md#names-on-the-network-devicesmd-d9)). A changing
  ID that only paired PCs recognise is noted for ROADMAP R21.
- **Security events:** `security.log` on each side (256 KB, then `.1`): pairing opened and
  closed, paired, refused, forgotten, connected, permissions, the display moved. Mac: 🔍 → Show
  Security Events (also in the Paired PCs menu); PC: next to the .exe, named on F8.
- **Guides:** [INSTALL.md](docs/INSTALL.md) (choosing between Macs, pairing a second PC,
  several PCs, removing a device), [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) (the security
  events), [PROTOCOL.md](docs/PROTOCOL.md) (before the proof, PAIR_ACCEPT's flag, the
  transcript), the README.
- **Still to look at by hand:** the security events on the real Mac and PC after pairing,
  forgetting and moving the display; a second start of the PC's receiver writing nothing there.

**Prompt:** `Start D9`

**Build.**
- **The threat table** in [docs/SECURITY.md](docs/SECURITY.md), extended for several devices:
  pretend Macs and PCs, taking the display, permissions, pairing time. For each attacker: the
  most they can do.
- **An attack test for each row,** or a stated limit. At least:
  - a stranger cannot interrupt, pair outside pairing time, or exhaust the Mac;
  - a wrong or changed Mac ID fails the handshake;
  - a forgotten PC is refused at once;
  - a view-only PC cannot control;
  - nothing an unproven device says deletes anything;
  - a new PC and a new Mac never fall back to 0.1.0 behaviour because of changed bytes.
- **Names on the network:** the Mac's chosen name is visible to everyone on the network while it
  listens. Decide, and document, whether to offer "hide this Mac": paired PCs then use its
  remembered address, and it is announced only while pairing is open.
- **Logs:** a short "security events" record: pairing opened and closed, paired, forgotten,
  refused, display moved.
- **Guides:** [docs/INSTALL.md](docs/INSTALL.md) (choosing between Macs, pairing a second PC,
  removing a device), [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md),
  [docs/PROTOCOL.md](docs/PROTOCOL.md) and the README.

**Done when.** Every row of the threat table has a test or a stated limit, and the guides
describe the app as it is after D1–D8.

---

## Testing with what you have

**One Mac and one PC: pretend Macs.** macOS can announce extra "Macs" from Terminal. Each runs
until you press Ctrl+C, and stopping it is "that Mac quit the app". This works from D1 on
(version 0.1.0 kept one Mac per answer, so pretend Macs from the same machine did not all show).

```bash
# A second "Mac" that leads to your real Mac app (same machine, same port)
dns-sd -R "ExternalDisplay-Test Mac" _externaldisplay._tcp local 9876

# A "Mac" that never answers: an address on your network that no device uses
dns-sd -P "ExternalDisplay-Ghost Mac" _externaldisplay._tcp local 9876 ghost-mac.local 192.168.1.250
```

Replace 192.168.1.250 with an address that is free on your network.

**From D2 on: a second copy of the Mac app** on the same Mac, with its own identity:
`tools/second-mac.sh`. It builds `dist/External Display.app` the first time (and with
`--build` after code changes), then starts it as "<computer name> (copy 2)" on port 9886. Click
Start Capture in the copy too. Its data is in
`~/Library/Application Support/ExternalDisplay/instance-2`.

**Two PCs:** your own laptops (D4, D5, D6).

**Two real Macs:** one session with your friend at the end (D8), with the checklist from that
step.

---

## After this file

D1–D9 are done here; what is left is checking them on the real machines (each step's "still to
check by hand", and the checklists in [TESTING.md](docs/TESTING.md)). Then go on with
[ROADMAP.md](ROADMAP.md), from R1 (the real-hardware check, whenever you have the benchmark
files). Its step R21 is covered by D6 and D9 here; what remains of it is a re-check after the
feature steps.
