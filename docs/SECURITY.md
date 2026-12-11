# Security

## What is protected, and from whom

**Threat model:** an attacker on the same network (café, office, home Wi-Fi with guests). They
can read, inject, modify, replay and drop traffic, and can run their own copy of either app.

| Goal | How |
|---|---|
| Nobody else sees the screen | Every video packet is AES-256-GCM encrypted with per-session keys |
| Nobody else injects mouse, keyboard or clipboard | Control messages are encrypted and authenticated. Before a device has proven who it is, only the handshake is accepted: anything else ends its connection (D9) |
| Only paired receivers connect | New receivers need the Mac user's approval and the verification code; paired receivers prove they hold the pairing key |
| Trust per PC, not all or nothing (D6) | Each paired PC may or may not use the mouse and keyboard and the clipboard; it may connect on its own or need an *Allow*; it may take the display or need a *Move it*. The Mac enforces this and drops (and counts) what a PC may not send. Forgetting a PC disconnects it at once, and a new connection is announced |
| No pairing requests from strangers (D5) | An unknown device gets a request only while the Mac user opened pairing ("Pair a new PC…", 2 minutes, or until the first PC pairs on a fresh Mac). Outside that, "pairing closed" and a quiet line on the Mac, no dialog. Five failed attempts close pairing |
| A receiver connects only to the right Mac | The Mac proves the same keys back (PAIR_ACCEPT carries an HMAC) |
| A connected PC cannot be pushed out (D4) | A new connection must prove who it is before it can affect the PC that shows the display. Another paired PC then waits until its user asks; an unknown device never gets past the handshake. Unproven connections are few, short-lived, and an address that keeps failing waits |
| Pairings survive pretenders (D3) | A Mac saying "I don't know you", or asking for a new pairing although the PC holds its key, only makes the PC ask the user. The key is replaced only by a pairing that succeeds, or removed by the user |
| Devices are told apart for sure (D2) | Each Mac has a random ID. It is announced as a hint and sent in the handshake, where the transcript hash covers it; the PC trusts it only after PAIR_ACCEPT |
| No man in the middle during pairing | Hash commitment + 6-digit code, compared by the user (typed on the PC); or the Mac's password, proven with CPace ([below](#pairing-with-a-password)) |
| A password that cannot be guessed offline | It never crosses the network; each attempt tests one guess, and the Mac takes five wrong ones, then pauses (1, 5, 15, 60 minutes) |
| Recorded traffic stays private later | Fresh ECDH keys per connection (forward secrecy); the long-term pairing key alone does not decrypt old sessions |
| No replayed or forged video | GCM tag over header and counter; a replay window refuses repeated counters |
| Keys at rest | Windows: DPAPI (current user). Mac: owner-only file (see limitations) |
| Logs leak nothing, and cannot fill the disk | No keys, verification codes, keystrokes or clipboard text are ever logged. Each log has a size limit, also while the app runs (D9) |
| What happened can be looked up (D9) | A short record of security events on each side ([below](#security-events-devicesmd-d9)) |

## Who can do what (DEVICES.md D9)

For every kind of attacker: the most they can do, what stops more, and the test that checks it
or the limit we accept ([Limitations](#limitations-known-accepted-for-now)). "Loopback" runs are
in `tests/integration/run-loopback.sh`; the unit tests are named by file. Every row was played
against the real apps.

| # | Who | The most they can do | What stops more | Checked by |
|---|---|---|---|---|
| 1 | **Anyone on the network, listening** | See that a Mac runs the app: its chosen name, its ID, the app version and the port ([names on the network](#names-on-the-network-devicesmd-d9)). See when two devices talk, how much, and the message types. | Everything after the handshake is encrypted (AES-256-GCM, keys per connection). The code and the pairing key never cross the network | Loopback `d9-attacks`: a relay records a whole session; the clipboard text and the key are not in it, only the handshake is plaintext. `SecureChannelTests` (vectors). Limits 4 and 7 |
| 2 | **Someone who recorded a session** and plays it again | Nothing. | A new connection gets a new Mac key, so the recorded proof does not match; video counters are accepted once | Loopback `d9-attacks` (the recorded session played again: no session, no click, no clipboard). `SecureChannelTests` (replay window) |
| 3 | **A stranger's device that connects to the Mac** (a pretend PC), outside pairing time | Be told "pairing closed"; the Mac shows a quiet line. Hold at most 8 unproven connections for at most 10 s each. | No pairing request (D5). Nothing an unproven connection does touches the PC that shows the display (D4). Anything but the handshake ends its connection; the fifth failure in a minute makes its address wait 30 s (D9). The Mac's memory for addresses and its logs have limits (D9) | Loopback `d4-handoff` (empty, random, half-open connections: no gap in the picture), `d5-pairing`, `d9-attacks` (a click, clipboard, "move the display here", an unknown type, a fake encrypted message, 2 GB announced, another protocol, a click after HELLO, HELLO twice: each connection ends; the address waits; 2,000 messages add no log lines). `ConnectionPolicyTests`, `AttackTests`. Limit 5 |
| 4 | **A stranger during pairing time** (after *Pair a new PC…*, or on a Mac with no PC paired) | Get one pairing request, with a name it chose, at its turn. It can compute its own code, so only the *Pair* click decides. Each turn of it needs *Not my PC*; five failed turns close pairing. | One request at a time; each code is bound to its own handshake; 5 failed attempts close pairing; 2 minutes | Loopback `d5-pairing` (one at a time, another's code refused, five failures close it, its time). `PairingWindowTests`. Limit 2 |
| 5 | **Someone in the middle** (an access point of theirs, ARP spoofing) | Drop, delay or cut a connection, or answer "busy", "pairing closed", "not this Mac", "update both" in the Mac's place: the PC waits or asks its user; the display is kept 30 s for a PC that lost its connection. In a new pairing, make the codes match with a chance of 1 in a million. | Every byte of HELLO, KEY_EXCHANGE and KEY_REVEAL is in the transcript; nothing is appended outside it (D9); after the proof everything is encrypted, and plaintext ends the connection; PAIR_ACCEPT's unproven flag cannot replace a key (D9) | Loopback `tampered-id`, `stripped`, `stripped-hello` (a 0.1.0 look-alike: no session); `d9-attacks` (HELLO's features changed: no session; PAIR_ACCEPT's flag flipped: the key is kept; a bit of an encrypted message, a plaintext click after the proof: the connection ends, nothing moves). `AttackTests`, `SecurityTests` (every bit changes the transcript; bytes moved between messages are refused). Limit 5 |
| 6 | **A pretend Mac** (announced on the network, or at an address the PC remembers or was given) | Be listed under a name of its choice (tagged if it takes another Mac's name; shown with its address and never chosen by itself if it claims the ID of the Mac used last). Show a PC that never paired with it a code request — the code is on that device's screen, not the user's Mac. Answer "pairing closed", "unknown device", "not this Mac": the PC waits or asks. | The Mac's ID and key are proven in the handshake. A record is deleted only by its user or after a proven FORGOTTEN (D3, D6). Before its proof a Mac may send only the handshake (D9). The PC's list holds at most 64 Macs (D9) | Loopback `d3-pretend-new`, `d3-pretend-key` (no code, no session, the record untouched), `d8-two-by-two` (another Mac at the address), `d9-attacks` (FORGOTTEN, PERMISSIONS, DISPLAY_STATE and ACCESS in plaintext, a key that is no key, every PAIR_REJECT reason: the record intact). `AppLogicTests` (two answers with one ID), `SecurityTests` (a flood of made-up Macs) |
| 7 | **A paired PC with fewer rights** (view only, no clipboard, asked each time, asked before it takes the display) | See the picture once allowed; wait; ask for the display. | The Mac enforces each right itself: input and clipboard it may not send are dropped and counted; none is sent to it | Loopback `d6-rights` (a view-only PC sends clicks and clipboard anyway: all dropped). `DeviceRightsTests`. Limit 8 |
| 8 | **A paired PC with every right** | What the Mac's user can do with the mouse, keyboard and clipboard, while it shows the display; take the display with Enter (the Mac then offers *Move back*). | That is what pairing grants. Every connection is announced on the Mac; *Forget…* ends it at once | Loopback `d6-rights` (the notice; forgotten: disconnected within a second). Limit 8 |
| 9 | **A paired PC posing as another paired PC** | Nothing more than itself. | Every PC has its own key | Loopback `impostor` (a wrong key for a known device ID) |
| 10 | **A forgotten PC that kept its key** (it was away, or its files were copied) | Nothing: to the Mac it is a stranger again ("pairing closed"; while pairing is open, a new request with a new code). | The Mac removed the key; forgetting a connected PC disconnects it | Loopback `d6-rights` (forgotten while connected), `d9-attacks` (forgotten while away, then its old key: no session, no request) |
| 11 | **A device that knows a PC's device ID** (it is in every HELLO) | Start a handshake in its name, or a goodbye ("forget me"): both fail at the proof. | The device ID only says which key to prove; a goodbye acts after the proof | Loopback `d9-attacks` (a goodbye in A's name without its key: nothing removed) |
| 12 | **Another Mac the PC is paired with** | See the picture and input of the sessions the PC's user starts with it. | It cannot prove another Mac's ID or key, or make the PC forget one (D3); a PC looking for one Mac uses nothing at another's address (D8) | Loopback `d3-*`, `d8-two-by-two` |
| 13 | **A program on the Mac** | As the same user: read the pairing keys (a 0600 file) — and the screen anyway. Take port 9876: the Mac moves to the next one and names it. | Another user cannot read the file. Whatever answers on the old port cannot prove the Mac's ID and key | Loopback `d8-ports`; `SeveralDevicesTests`. Limit 3 |
| 14 | **A program on the PC** | As the same Windows user: use the pairing keys (DPAPI works per user) — and see the receiver's window anyway. | Another user cannot unseal them. The video port is exclusive (D8) | `SecureChannelTests` (DPAPI), `SystemTests`. Limit 3 |
| 15 | **Someone holding the PC or the Mac** (lost, stolen) | On the PC, with the user's Windows login: what that PC was allowed. On a Mac without FileVault: read the key file from another system. | DPAPI; FileVault. *Forget…* on the other side ends that device's access ([INSTALL.md](INSTALL.md#removing-a-device)) | Forgetting: loopback `d6-rights`, `d9-attacks`. Limit 3 |
| 16 | **Someone flooding the network or the ports** | Slow or stop the picture, and keep new connections from forming while it lasts. | Forged video packets are rejected before decoding; a flood of messages cannot grow a log past its limit (5 MB, then one old file; the security record 256 KB) | Loopback `d9-attacks` (600 made-up video packets: rejected, the picture goes on; a message flood). `AttackTests`, `SecurityTests` (logs while running). Limit 5 |
| 17 | **A paired PC, with a screen for each PC** (SCREENS.md S2) | See its own screen of the Mac (and, if set on the Mac, the Mac's own screen); with every right, control the Mac while it has control (S3, row 18). Take one of the four screens, so a fifth PC waits. | Nothing of another PC's screen reaches it unless the Mac's user lets it watch other screens (row 19): each PC that shows a screen has its own video channel, encrypted with its own session. Input and clipboard of the PCs that watch are dropped and counted, as for a view-only PC. A stranger still gets no screen (rows 3, 4). The Mac's user ends a PC's screen with *Forget…* (at once), with *Stop this screen* (S5: disconnected until its user connects again; in the security record) or by choosing *One PC at a time* | Loopback `s2-screens` (only A's input arrives; each PC gets frames of its own size only; a PC's loss touches only its own stream), `s2-full`. `ScreenPlanTests`. S7: `s7-soak` (a PC connected twice at once holds one screen, 8 s; every event of one PC leaves the others' frames without a pause over 100 ms) |
| 18 | **A paired PC that takes control** (F9, SCREENS.md S3) | With *F9 takes them*: take the Mac's mouse and keyboard from the PC that has them, at any time, as often as its user presses F9. With *F9 asks me first*: only when the Mac's user says yes, or when control is free (nobody has it, its PC lost its connection, or 2 minutes without its input). Keep control while its connection drops, for as long as its screen is kept (30 s). | The Mac decides, not the PC: CONTROL_REQUEST is only read inside the PC's proven session, and only from a PC that shows a screen and may control. A view-only PC never gets control (refused, in the security record once a minute). One question per PC at a time; no answer in 60 s is *Keep them*. Every move between two PCs is in the security record, with why. The PC that loses control gets nothing more taken (its held keys and buttons are let go). The Mac's user can *Give back*, set a PC to ask first or view only, or *Forget…* it. Limit: two PCs set to *F9 takes them* can take it from each other as often as their users like (each F9 only 0.75 s after the last move on that PC) | Loopback `s3-control` (only the controller's input and clipboard arrive; asks first, kept, given; free after a pause; away; view only refused and recorded). `ControlTests`. Gone through again in S7, and played round and round in `s7-soak` |
| 19 | **A paired PC that watches another screen** (SCREENS.md S4) | With *May watch other screens* (off by default): show any other PC's screen whose app can tell its user, or the Mac's own screen, live, for as long as it likes; with control, use the Mac on that screen. | Without the setting nothing is listed and every WATCH_REQUEST is refused, read only inside its proven session and recorded (one line per 30 s). The screen's own PC is told at once who watches (SCREEN_WATCHERS; its security record too); the Mac's window lists the watchers of every screen, also its own; the Mac's security record has every start, end and refusal. A PC before S4 cannot be told, so its screen is never listed. Every frame is encrypted for each watcher with its own key: a watcher learns nothing about the owner's session. A slow watcher cannot spoil the owner's picture (the bitrate stays at half the owner's at least; far below that it is sent back). The Mac's user switches the setting off and the watcher shows its own screen at once. Limit: a watcher sees everything on that screen, as the owner does: the setting is for people who may | Loopback `s4-watch` (refused and recorded without the right; three watchers; one at 20 % loss sent back; control while watching; the Mac's own screen; the owner leaving). `WatchTests`. Gone through again in S7, and played round and round in `s7-soak` |
| 20 | **Someone at the Mac while PCs use it** (SCREENS.md S5) | Use this Mac's own desktop, unlocked, while PCs show screens: the app keeps the Mac awake for them, and its display on (measured: the PCs' screens get no picture while it sleeps), so the "lock after the display turns off" never starts. | The switch *Keep the Mac awake for its PCs* (on by default) and the window's note say it; the Mac's user locks it by hand (⌃⌘Q) when leaving it. The assertions are named ("External Display: PCs connected", "… PCs show screens") and end with the last PC. Limit: by design an attended-or-locked Mac — the app does not lock it | `HubTests` (the assertions taken and let go); loopback `s5-hub`, `s5-awake` (held all the time, let go after), real mode `s5-display-sleep`. Gone through again in S7, and played round and round in `s7-soak` |

**Several PCs at once, gone through in SCREENS.md S7:**

| Threat (SCREENS.md S7) | Row | Checked by |
|---|---|---|
| A paired PC that fills the Mac's screens | 17 | At most two screens per PC, one per monitor (S6): a second connection with the same key for the same monitor takes the first one's place (D4), never another screen — `s7-soak` (8 s of two at once: one screen), `TwoMonitorTests` (each replaces only its own); any monitor number but 0 counts as the second. Four screens in all, then "full" — `s2-full`, `ScreenPlanTests`; a second monitor counts against the four, and is turned away (DISCONNECT, after its proof) while the Mac shows one PC at a time — `s6-two-monitors`. A PC can only be paired with the Mac's user's *Pair* click (D5) |
| Watching without the right | 19 | Refused and in the security record, nothing made — `s4-watch`, `WatchTests` |
| Taking control without the right | 18 | View only refused and in the security record — `s3-control`, `ControlTests` |
| One PC's key used for another | 9 | Every PC has its own key; a wrong key for a known device ID gets no session — `impostor`, `d9-attacks` |
| The owner of a watched screen not told | 19 | SCREEN_WATCHERS at once, and both security records; a PC whose app cannot be told is never listed — `s4-watch`, `WatchTests` |
| Someone at the unattended Mac | 20 | A stated limit: the display stays on while PCs show screens; lock it by hand |

## Pairing with a password

Since 1.1 the Mac's user may set a password; a new PC then pairs by typing it, with no click on the
Mac ([PROTOCOL.md](PROTOCOL.md#pairing-with-the-macs-password)). What changes for each attacker:

- **Someone listening:** sees two 32-byte shares and the handshake. They give no way to test a
  guess offline (CPace: the shares are random points of a group whose generator only the password
  gives).
- **A stranger's PC:** gets one guess per connection. Wrong ones are counted on the Mac from every
  address together: five, then a pause of 1, 5, 15, 60 minutes; each is in the security record, and
  the Mac's window says when the pause starts. A 6-character password at 5 tries an hour is out of
  reach; choose one nobody would guess, as for a Wi-Fi network.
- **A pretend Mac:** learns whether one guess was right per attempt the user makes — no more than
  the user typing a wrong password into it. It never gets the password itself.
- **Someone who copies the Mac's files:** finds `access-password.json` (0600): the PBKDF2 verifier,
  200,000 rounds with the Mac's ID as salt, never the password. With it they could pair a PC — so
  could they with the pairing keys beside it (limit 3).
- **Who knows the password** gets what a newly paired PC gets: the rights the Mac gives new PCs
  (Paired PCs changes them, *Forget…* ends them). Changing the password does not remove paired PCs.
  Removing it brings back the code and the click.

**Why not a hash of the password in the handshake.** Any value a listener sees that depends on the
password lets them try a dictionary at leisure. CPace is the CFRG's recommended balanced PAKE; it
needs one thing the platforms do not offer, hashing to a point of P-256, done per RFC 9380 in a
small constant-time module on each side (`P256Map.swift`, `P256Map.cpp`), checked against the RFC's
vectors. Everything else is CryptoKit and CNG as before.

**WHO** (listing Macs on other networks) answers anyone who connects with what the Mac's Bonjour
announcement says anyway: its ID, name, version and whether it has a password.

## Construction

Only standard primitives, from the platforms' own libraries: **CryptoKit** on the Mac and
**CNG (bcrypt)** on Windows.

| Purpose | Primitive |
|---|---|
| Key agreement | ECDH on P-256, a fresh key pair per connection |
| Commitment, transcript | SHA-256 |
| Key derivation | HKDF-SHA256 (RFC 5869) |
| Key confirmation | HMAC-SHA256 |
| Encryption | AES-256-GCM, 96-bit counter nonces |
| Randomness | `SecRandomCopyBytes` / `BCryptGenRandom` (via CryptoKit / CNG) |

The full message flow is in [PROTOCOL.md](PROTOCOL.md#handshake).

**Why the hash commitment matters.** HELLO commits to the PC's key before the Mac reveals its own,
and the Mac only reveals after the commitment. Without it, a man in the middle could try key after
key until both sides showed the same 6-digit code (about a million tries, well under a second).
With it, the attacker has to fix their keys before seeing the other side's, so they fool the code
with probability 10⁻⁶. This is the approach of ZRTP (RFC 6189) and Bluetooth's numeric
comparison.

**Why both the code and an approval click.** The code proves there is no one in the middle
between the user's PC and the user's Mac. But anyone who connects can compute their own session's
code, so the code alone cannot prove that the connecting device is the user's PC. The Mac
therefore also needs the user to click **Pair**. That button only unlocks after the PC has
confirmed the code.

**Paired reconnects.** The stored pairing key is mixed into the key derivation. A device without
the key cannot produce the confirmation HMAC, which gives mutual authentication with fresh keys
every session.

**Who the Mac is (DEVICES.md D2).** The Mac's ID and name travel twice:
- **In its Bonjour TXT record.** Anyone can announce anything there. The PC uses it only to list
  the Mac and to find it again after it moved or was renamed. If two answers claim the ID of the
  Mac used last, the PC shows both, tagged with their addresses, and connects to neither by
  itself.
- **In KEY_EXCHANGE.** The transcript hash covers it, so changing it on the way gives the two
  sides different keys: the codes differ, or the Mac's proof fails. A flag the Mac always sets
  stops anyone in between from making a new Mac look like a 0.1.0 one, which sends no identity
  ([PROTOCOL.md](PROTOCOL.md#handshake-extensions)).

The PC stores the Mac's ID and name with its pairing only after the handshake verified. Names are
shown cleaned on both sides: no control characters and none that change the writing direction,
so a name cannot be drawn to look like another, at most 63 bytes.

**Every paired Mac (DEVICES.md D3).** Before D3 the PC deleted its one pairing as soon as
anything that answered as the Mac said "unknown device": any device on the network could make the
PC forget its Mac, again and again. Now the PC keeps one record per Mac and never deletes one on
a Mac's word. A device that copies a Mac's ID gets nothing:
- **It says "new pairing":** the PC asks the user first, and holds back KEY_REVEAL, so not even
  a code is computed.
- **It says "paired":** it cannot prove the key, so the handshake fails.
- **It refuses the PC's key:** the PC asks. If the user agrees, the new pairing still needs the
  real Mac's code.

Pairing again with one Mac uses a device ID of its own for it, so the other Macs' pairings stay
as they are ([PROTOCOL.md](PROTOCOL.md#device-ids-and-which-key-for-which-mac-devicesmd-d3)).
`pairings.dat` is sealed with DPAPI and written beside first, then swapped in, so a crash cannot
leave it half written.

**Several PCs (DEVICES.md D4).** Before D4 the Mac dropped its PC for any new connection, before
any proof: anyone on the network could interrupt the picture, as often as they liked, with one
empty TCP connection. Now each connection has its own handshake and session, and nothing a
connection does before PAIR_CONFIRM verifies (or the Mac user approves its pairing) touches the
PC that shows the display. Even then only the same PC (a reconnect after a network drop)
replaces it at once; another paired PC waits, authenticated, and moves the display only when its
user presses Enter. The Mac shows each move with *Move back*. "In use by …" and "move the display
here" are sent only inside the encrypted session, so a stranger learns neither which PC shows
the display nor how to move it. Strangers cannot keep the Mac busy for long either
([PROTOCOL.md](PROTOCOL.md#more-than-one-pc-devicesmd-d4)): HELLO within 3 s, the handshake
within 10 s, handshake messages of at most 4 KB, 8 unproven connections at once (a silent one
makes room for a new one), one new PC pairing at a time, and an address with 5 failed
handshakes in a minute waits 30 s.

**Pairing only when you ask for it (DEVICES.md D5).** Before D5 any device that connected put a
pairing request on the Mac's screen, with a name it chose itself, as often as it liked. A request
nobody expected is how a wrong device gets approved: someone clicks *Pair* to make it go away.
Now an unknown device gets a request only while the Mac's user has opened pairing: for 2 minutes
after *Pair a new PC…*, or on a Mac with no PC paired yet until the first one pairs (the first
pairing stays as simple as before). Outside that time the Mac answers HELLO with "pairing closed"
and shows a quiet line, never a dialog. Inside it, requests come one at a time in order of
arrival, each with its own code bound to its own handshake, so one PC cannot confirm another's
code. Five failed attempts (wrong codes, *Not my PC*, attempts that stop halfway) close pairing:
someone trying codes gets five tries per click, each 1 in a million. A successful pairing closes it
too. The request shows the PC's name and address, the code large, what to do, and *Not my PC*.

**What each PC may do (DEVICES.md D6).** Before D6 a paired PC could do everything: move the
Mac's mouse, type, read and write its clipboard, take the display, connect whenever it liked; and
forgetting it took effect only when it next connected. Now each pairing carries its own
permissions, kept with the key on the Mac. The Mac enforces them itself: input and clipboard
from a PC that may not send them are dropped and counted, whatever that PC claims, and no
clipboard is sent to it. A PC that should be asked about is held after its proof, with nothing
allowed, until the Mac's user clicks *Allow*. Forgetting a PC disconnects it at once; a PC of D6
is told inside its proven session and forgets that Mac too, so the next attempt is a new pairing
(closed unless *Pair a new PC…* was clicked). Every new connection shows a line, and a macOS
notification when the app runs as an app, naming the PC and what it may do: a connection the
user did not start gets noticed. A PC that forgets a Mac tells it (a goodbye connection), and the
Mac removes that pairing only after the PC proved its key.

**Addresses (DEVICES.md D7).** A typed or remembered address is only a place to try. Whatever
answers there must prove it is the paired Mac (its ID and key, in the handshake), so an address
that now belongs to another device gets nothing but a failed handshake. The PC remembers an
address only after the Mac proved itself; addresses from discovery answers, which anyone can
send, are tried but never stored.

**Several devices (DEVICES.md D8).** What a device on the same network can do, before and after:
- *An old address that is another Mac's now.* Before, a PC trying a remembered address showed
  that Mac a pairing request or a quiet line, and a PC paired with both Macs connected to the
  wrong one and showed it. Now the PC names the Mac it wants in HELLO; a Mac of D8 that is not it
  says "not this Mac" and shows nothing, and the PC also refuses a Mac whose ID in KEY_EXCHANGE
  is not the one it wants. The name it sends is the Mac's ID, which the Mac announces anyway. A
  device that lies "not this Mac" only makes the PC skip that address, which it could achieve by
  not answering.
- *The display kept for a PC that lost its connection.* For 30 s only the PC that showed it can
  take it back, and only by proving its key, as any paired PC; an unknown device cannot use it.
  A waiting paired PC can still take it with Enter. It ends early when the Mac's user forgets
  that PC, and a PC that says DISCONNECT keeps nothing.
- *A program that holds the Mac's port.* Before, two programs could share TCP 9876 (both with
  SO_REUSEPORT) and connections went to either; the Mac retried silently when it could not
  listen at all. Now it listens on the next free port, announces that one, and names the program
  holding the usual one (this user's programs; another user's shows as "another program"). A
  program on the old port cannot pass for the Mac: whatever answers must prove the Mac's ID and
  key. On the PC the video port is exclusive: before, another program could bind UDP 9877 too
  (SO_REUSEADDR) and receive part of the video. It still could not decrypt it.
- *The app started twice.* A second copy of the same app on one machine (the same data folder on
  the Mac, the same Windows session on the PC) shows the first one's window and ends before it
  writes anything. The lock is local; nothing on the network changes.

D5 narrows *when* a request can appear; the code and the *Pair* click stay as they were ("Why
both the code and an approval click", above). Whoever gets a request can compute that request's
code, so only the click says it is the user's PC.

**The review of D9: found and fixed.** Every row of the table above was played against the real
apps, and the code read for what an unproven device can reach. Before and after:
- *PAIR_ACCEPT's "newly paired" flag is outside the Mac's proof.* Its HMAC covers the
  transcript, not that byte. Before, the PC believed the byte: someone in between who flipped it
  during an ordinary reconnect made the PC replace its working key with this session's (the
  next connection then needed a new code), or keep no key after a new pairing. A pairing
  destroyed on an unproven word: what rule 5 forbids. Now the PC goes by its own handshake (it
  used the stored key, or the code; KEY_EXCHANGE's mode is in the transcript) and records a
  mismatch in its security record.
- *Messages out of turn before the proof.* Before, the Mac dropped a click, clipboard text or an
  unknown type from a device that had not proven itself, one log line each, and kept reading:
  within the 10 s of a handshake a stranger could write megabytes into the log. A pretend Mac
  could do the same to the PC. Now the first message that is not part of the handshake ends the
  connection, and on the Mac it counts as a failed handshake.
- *Logs that grow while the app runs.* Before, both logs were rotated only at start; a flood
  over hours could fill the disk. Now each log moves to `<name>.1` whenever it reaches 5 MB, and
  what a stranger can repeat is written at most once per interval. The Mac's memory for
  addresses (failures, pauses, log limits) and the PC's list of announced Macs are capped too,
  so a flood from many addresses cannot grow them without end.
- *Bytes after a fixed message.* The Mac took KEY_REVEAL and PAIR_CONFIRM by their first 65 and
  32 bytes and ignored the rest, which no hash covered. Harmless, but now they must be exactly
  that long, as the PC sends them. Before the proof, handshake messages are at most 4 KB on the
  PC too (4 MB before).
- *Plaintext only for the handshake.* Each side now refuses to send anything else unencrypted,
  so a mistake elsewhere can never put a click or clipboard text on the wire in the clear.
- *Checked and left as it is.* The transcript hashes HELLO, KEY_EXCHANGE and KEY_REVEAL one after
  the other without their lengths, as 0.1.0 does. Someone could move the end of HELLO to the
  front of KEY_EXCHANGE without changing the hash; but the PC reads KEY_EXCHANGE by position, so
  the flag and the Mac's key are then out of place and the handshake is refused (`SecurityTests`
  shows it for every such move). Changing the hash would break every pairing and 0.1.0.

## Names on the network (DEVICES.md D9)

While the Mac app listens (from **Start** to **Stop**), every device on the same
network can see its Bonjour announcement: the service name "ExternalDisplay-<name>", and in the
TXT record the name chosen on the Mac, its ID, the app version and the port. The PC needs them to
list the Mac, to find it again after its address changed, and to tell two Macs apart.

**Decision: no "hide this Mac" for now.** Hiding would announce the Mac only while pairing is
open, and paired PCs would connect to its remembered address. We decided against it:
- *It hides nothing that protects the Mac.* The port still answers, and everything that matters
  is proven in the handshake; a port scan finds the Mac without any announcement.
- *A hidden Mac is lost when its address changes* (a router restart at home, every café): each PC
  then needs the address typed in, or pairing opened, which announces it anyway. PCs before D7
  could not find it at all.
- *The PC's choice would get worse.* Since D8 the PC prefers a Mac that answers on this network
  to a remembered address, which is what keeps it on the office Mac at the office. A hidden Mac
  would lose against any announced one in the same room, and finding it would need the PC to
  probe remembered addresses, which counts as connections on the Mac (D4).
- *macOS announces the computer's name itself* (AirPlay Receiver, Handoff, file sharing when it
  is on).

What to do instead, on a network you do not trust:
- give the Mac a neutral name in the app (Settings, ⌘,): only that name is
  announced, not the computer's;
- click **Stop** (or quit): nothing is announced and nothing listens;
- macOS's own announcements are in System Settings → General → AirDrop & Handoff (AirPlay
  Receiver) and → Sharing.

The ID in the announcement stays the same on every network, so someone who collects
announcements in several places can tell it is the same Mac (limit 7). Hiding it from strangers
while paired PCs still recognise it would need an identifier that changes and that only paired
PCs can resolve: a protocol change, noted for [ROADMAP.md](../ROADMAP.md) R21.

## Security events (DEVICES.md D9)

Each side keeps a short record of what matters for security, beside its log:

| | File | Opens with |
|---|---|---|
| Mac | `~/Library/Logs/ExternalDisplay/security.log` (`security-2.log` for a second copy) | 🔍 → **Show Security Events**, or **Paired PCs → Security Events…** |
| PC | `security.log` next to `ExternalDisplayReceiver.exe` | F8 names it |

One line per event, with the date and time: pairing opened and closed (and why), paired, a
pairing turned down or not finished, refused (an unknown PC while pairing is closed, a PC that
did not prove its key, a connection that broke the protocol, an address that failed five times),
connected, asked and allowed, forgotten (on which side, why), permissions changed, the display
moved, kept or back; on the PC also a Mac that did not prove its keys, one that is not the Mac
it looks for, a handshake changed on the way, and a Mac that asked for a new pairing although
the PC holds its key. Names, short IDs and addresses only: never keys, codes, clipboard text or
keystrokes. Each record holds 256 KB, then moves to `security.log.1`. What a stranger can repeat
endlessly is written at most once a minute per address, with the number held back meanwhile
("(and 37 more like it before)"), so a flood cannot push the real events out.

**Version 1 was not safe.** It sent the PIN, and then the long-term key itself, over the network in
plaintext, and nothing was encrypted. Version 2 deletes all version 1 pairings on first start, so
every receiver pairs again once.

## Verification

- **Cross-platform vectors.** The Mac generates the ECDH secret, transcript hash, code, every
  derived key, the confirmation MACs and an AES-GCM ciphertext. The Windows tests reproduce them
  byte for byte (`SecureChannelTests.cpp`), and the Mac tests check the same values
  (`SecureChannelTests.swift`).
- **Standards.** HKDF (RFC 5869) and HMAC (RFC 4231) are checked against the published test
  vectors.
- **Startup self-test.** Windows checks its ECDH byte order against a known answer at startup.
  CNG returns raw secrets in an unusual byte order, and the check catches that instead of
  assuming it. The receiver refuses to run if the self-test fails.
- **End-to-end attack scenarios.** Pairing, paired reconnect, a receiver with a wrong key, a wrong
  code typed, and the Mac user rejecting are all exercised against the real code by
  `tests/integration/run-loopback.sh`. Through `mitm-proxy.py` it also changes the handshake on
  the way: one bit of the Mac's ID, the Mac's identity removed with its flag cleared, the PC's
  HELLO extension removed. No session may result. Old apps (0.1.0) are tested against new ones
  from git, in both directions.
- **A connected PC cannot be pushed out (D4).** While PC A shows the display, the loopback test
  opens an empty connection, sends random bytes and a HELLO of random bytes, connects an
  unknown PC (it gets a pairing request, nobody types the code; a second new PC meanwhile is
  told "busy" before any code, and gets its code once the first has gone), opens 100 half-open
  connections and connects the paired PC B through them. A's frames may not stop for more than
  100 ms (the longest gap is about 25 ms); B must connect despite the 100 and wait. B gets the
  display only after Enter; the Mac's Move back and A's Enter bring it back; A reconnects after
  both kinds of drop within a second. The limits themselves are unit-tested
  (`ConnectionPolicyTests.swift`).
- **What each PC may do (D6).** The loopback test makes a streaming PC view only and has it send
  clicks, keys and clipboard text anyway, as an older or hostile PC would: the Mac drops and
  counts every one, and nothing arrives until it is allowed again. "Ask each time": the PC waits,
  authenticated; *Not now* leaves it waiting for its user; *Allow* lets it in. "Ask before it
  takes the display": kept, then moved. Forgetting a PC on the Mac disconnects it within a second,
  and it forgets the Mac too; a PC that forgets the Mac makes the Mac remove it. After both apps
  restart, both lists are as they were left (`DeviceRightsTests.swift` checks the storage and its
  update from the file of D5).
- **Pairing only when you ask for it (D5).** On a fresh Mac the first PC pairs without a click.
  Then an unknown PC gets no request (the Mac writes no code), waits for Enter without trying
  again, and is closed out again on an early Enter; after *Pair a new PC…* it pairs. Two unknown
  PCs at once get one request at a time, in order; *Not my PC* turns the first down, and the
  second cannot confirm with the first one's code. Five wrong codes close pairing, and so does
  its time. The rules are unit-tested (`PairingWindowTests.swift`), and a 0.1.0 receiver is
  checked against a closed Mac: it retries quietly and pairs once pairing opens.
- **Every paired Mac (D3).** The loopback test pairs with two Macs holding different keys and
  switches between them without a code. A pretend Mac with Mac A's ID, once without A's key and
  once with a wrong one, gets no session and leaves A's record untouched. Forgetting one Mac
  leaves the other; a Mac that forgot the PC leads to a question, then a new code. The update
  from a 0.1.0 receiver keeps its pairing (paired by the 0.1.0 code, then reconnected by the new
  one without a code).
- **Identity vectors.** The extended HELLO and KEY_EXCHANGE bytes, their transcript hash, code
  and keys are computed three times: by an independent script, by the Mac
  (`IdentityTests.swift`) and by Windows (`SecureChannelTests.cpp`, `IdentityTests.cpp`). The
  wanted-Mac record of D8 too.
- **Attacks (D9).** The rows of [the threat table](#who-can-do-what-devicesmd-d9), played by
  loopback `d9-attacks` in one run against the real Mac sender, while PC A shows the display
  (it may not stop for more than 100 ms): someone in the middle records A's session (clicks and
  clipboard text arrive; the recording holds neither the clipboard text nor the key, and only
  handshake messages are plaintext, both ways) and plays it again (no session, nothing moves);
  strangers send a click, clipboard text, "move the display here", an unknown type, a fake
  encrypted message, a 2 GB length, another protocol, a click after HELLO with A's device ID,
  HELLO twice (each connection ends at once; the address waits after five; 2,000 messages in one
  connection add no log lines); a goodbye in A's name without A's key (nothing removed); someone
  in the middle changes PC C's HELLO (no session, nothing deleted), flips PAIR_ACCEPT's flag (C
  keeps its key and reconnects without a code), changes one bit of an encrypted message or adds
  a plaintext click after the proof (the Mac ends the connection, nothing moves); C forgotten on
  the Mac, then its old key ("pairing closed", no request; with pairing open it is asked about,
  no session); a pretend Mac sends FORGOTTEN, PERMISSIONS, DISPLAY_STATE and ACCESS in plaintext,
  a key that is no key and every PAIR_REJECT reason (the PC's record intact); 600 made-up video
  packets (rejected, the picture goes on). Both security records must name these events, and
  afterwards no log may contain the clipboard text, a code typed or a key (hex or base64). The
  unit tests: `AttackTests.swift` and `SecurityTests.cpp` (only handshake types before the
  proof, both ways; every bit of the handshake in the transcript; bytes moved between messages
  refused; failures from 20,000 addresses; logs and records at their limits while running; a
  flood of made-up Macs).
- **Several devices (D8).** The loopback test runs two Macs and two PCs at once. A PC looking for
  Mac 1 at Mac 2's address (one paired with both, one paired with neither, while pairing is open
  there) uses nothing there, and Mac 2 shows nothing: no request, no line. Both PCs vanishing at
  once and the Mac sleeping with two PCs waiting leave the display with the PC that had it; it
  is kept only for its time; a PC whose user quits keeps nothing. With the Mac's TCP port and the
  PC's UDP port held by other programs, pairing and streaming work on others, and a second
  receiver never shares the first one's port (`SystemTests.cpp`, `SeveralDevicesTests.swift`).

## Limitations (known, accepted for now)

1. **Our own composition of standard primitives.** It follows established designs but has not
   been formally verified or audited. TLS and DTLS were rejected:
   - Windows SChannel has no PSK mode.
   - Certificate pinning on both sides adds a lot of code.
   - Pairing would still need a code.

   Noise would need third-party libraries on both platforms. A future version could move to a
   PAKE (CPace/SPAKE2) once both platforms offer one natively.
2. **The 6-digit code** gives a 1-in-a-million chance against a man in the middle per pairing
   attempt. That is the same trade-off as Bluetooth. Since D5 there are at most five attempts per
   "Pair a new PC…", and pairing closing after failed attempts is shown on the Mac.
3. **Mac key storage is a file with 0600 permissions, not the Keychain.** Development builds are
   ad-hoc signed and change signature on every build, and Keychain items then prompt for access
   after each rebuild. A signed release build should move the keys to the Keychain:
   `PairingManager` is the only place that touches storage.
4. **Metadata is visible:** message types, sizes and timing (headers are authenticated, not
   encrypted). The content is not.
5. **Denial of service** by a LAN attacker is not fully prevented. They can drop packets or flood
   the ports; they cannot read or inject content. Since D4 they can no longer push out the PC
   that shows the display, and one address cannot keep the Mac busy for long. An attacker with
   many addresses can still keep new PCs from connecting while the attack lasts; the PC that
   already shows the display keeps it. While pairing is open, a stranger can take its turn in
   the queue (each turn needs *Not my PC*); five such turns close pairing again. Someone in the
   middle can answer for the Mac before any proof ("busy", "pairing closed", "not this Mac",
   "update both"): the PC waits or asks its user, and deletes nothing. A flood of made-up Macs
   can crowd the PC's list (it holds 64); a remembered or typed address still works.
6. **Clipboard:** text sent to the other machine is visible there, by design. Turn off clipboard
   use for sensitive content.
7. **The Mac's ID is announced on every network** while it listens, the same everywhere, so it
   can be recognised from one network to the next ([names on the network](#names-on-the-network-devicesmd-d9)).
   The name announced is the one chosen in the app.
8. **A paired PC is trusted with what it may do.** With mouse and keyboard allowed, it can do what
   the Mac's user can; while connected, it sees whatever the virtual display shows. Each
   connection is announced on the Mac and recorded; *Forget…* ends it at once.

## Reporting

Please report security problems privately to the repository owner rather than in a public issue.
