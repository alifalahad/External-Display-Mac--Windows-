# Protocol (version 2)

Definitions: `mac-sender/ExternalDisplay/Network/Protocol.swift` and
`windows-receiver/src/Network/Protocol.h`. Both must change together; the tests check the layout
on each side (`ProtocolTests.swift`, `PipelineMetricsTests.cpp`, `SecureChannelTests.*`).

Integers are **little-endian**, except the two security fields marked *big-endian* below.

## Channels

| Channel | Port | Direction | Carries |
|---|---|---|---|
| TCP | 9876 (Mac listens; a second copy of the app 9886, …). From D8 on, when another program holds it, the next free one of ten | both | handshake, control, input, clipboard, statistics. The PC connects to the port the Bonjour service announces (from D2 on; before, always 9876) |
| UDP | 9877 (PC listens). From D8 on exclusive, and the next free one of ten (then any) when another program holds it; HELLO says which | Mac → PC | video |
| mDNS | 5353 | — | the Mac advertises `_externaldisplay._tcp` with a TXT record ([below](#bonjour-txt-record)) |

## Header (28 bytes, every message)

| Offset | Size | Field | Notes |
|---:|---:|---|---|
| 0 | 4 | magic | `"EXDP"` (0x50445845) |
| 4 | 1 | version | **2**. A mismatch is refused: `PAIR_REJECT(version)` |
| 5 | 1 | type | see below |
| 6 | 2 | flags | bit 0 keyframe · bit 1 timing prefix · bit 2 **encrypted** |
| 8 | 4 | sequence | TCP: per-sender message counter. UDP: per-packet counter (gaps = loss) |
| 12 | 8 | timestamp | PING: sender clock. PONG: Mac clock (µs). Video: µs since stream start |
| 20 | 4 | payload length | bytes after the header (including counter and tag when encrypted) |
| 24 | 4 | CRC-32 | plaintext messages: over header (CRC = 0) + payload. Encrypted: 0 (the tag protects them) |

## Messages

| Type | Name | Direction | Payload | Encrypted |
|---|---|---|---|---|
| 0x01 | HELLO | PC → Mac | 162 bytes, then an extension from D2 on (below) | no |
| 0x03 | WHO | PC → Mac | — : which Mac is this? Before any handshake; the Mac answers I_AM and shows nothing ([below](#who-and-i_am)) | no |
| 0x04 | I_AM | Mac → PC | the records KEY_EXCHANGE carries: ID, name, app version, macFeatures | no |
| 0x80 | KEY_EXCHANGE | Mac → PC | 73 bytes, then the Mac's identity when asked (below). Mode 2: pair with the Mac's password ([below](#pairing-with-the-macs-password)) | no |
| 0x85 | PASSWORD_SHARE | both | exactly 32 bytes: one side's share of the password exchange (mode 2 only) | no |
| 0x84 | KEY_REVEAL | PC → Mac | exactly 65 bytes: PC's ephemeral public key | no |
| 0x81 | PAIR_CONFIRM | PC → Mac | exactly 32 bytes: HMAC(confirm-win, TH) | no |
| 0x82 | PAIR_ACCEPT | Mac → PC | 40 bytes: newlyPaired u8, 7 reserved, HMAC(confirm-mac, TH). The HMAC does not cover newlyPaired: from D9 on the PC ignores it ([below](#before-the-proof-devicesmd-d9)) | no |
| 0x83 | PAIR_REJECT | Mac → PC | 4 bytes: reason u8 (0 generic, 1 user rejected ("Not my PC"), 2 unknown device, 3 version, 4 bad handshake, 5 busy: try again later (D4), 6 pairing closed (D5), 7 not this Mac (D8), 8 wrong password, 9 too many wrong passwords: none taken for a while) | no |
| 0x02 | WELCOME | Mac → PC | — | yes |
| 0x10 | START_STREAM | Mac → PC | width, height, fps, bitrate, codec (u32 each). fps is the rate at the start: the Mac may change it later without a new START_STREAM (step 7) | yes |
| 0x11 | STOP_STREAM | Mac → PC | — | yes |
| 0x20 / 0x21 | PING / PONG | both | PONG: the PING's timestamp (u64), so the PC can sync clocks | after auth |
| 0x30 | KEYFRAME_REQ | PC → Mac | — (the Mac makes keyframes only when asked, plus one a minute) | yes |
| 0x50 | QUALITY_REPORT | PC → Mac | loss ×100, RTT ms, frames dropped, queue depth, latency µs (u32 each) | yes |
| 0x51 | SENDER_STATS | Mac → PC | capture FPS ×100, encode FPS ×100, CPU % ×100, RAM MB, encoder kbps, target kbps, flags, pacing spread µs (0: not paced) | yes |
| 0x52 | RATE_FEEDBACK | PC → Mac | 16 bytes every 100 ms while streaming: how long packets wait on the way (below) | yes |
| 0x60 | INPUT_EVENT | PC → Mac | 24 bytes: type, button, key code, modifiers, x, y, scroll x, scroll y (x, y are 0…1 across the video). In a move, scroll x and y are how far the PC's mouse pushed beyond its screen's edge where its pointer is stuck (0 otherwise): the Mac's Dock comes to that screen when pushed at its bottom. A Mac that does not know this ignores them | yes |
| 0x70 | CLIPBOARD | both | UTF-8 text (≤ 1 MB) | yes |
| 0x90 | RECEIVER_CAPS | PC → Mac | 20 bytes (8 before SCREENS.md S2; 28 from a second monitor's connection, S6): flags u32 (bit 0: the PC draws the pointer; bit 1: send VIDEO_PARITY; bit 2: pace datagrams), refresh rate u32 (Hz of the screen showing the picture, 0 = unknown: the Mac streams at most that many frames per second, step 7), then from S2 that screen's width and height in pixels and its scale in percent (u32 each, 0 = unknown; [below](#a-screen-for-each-pc-screensmd-s2)), then from S6 where the second monitor is: side u8 (1 right of the first, 2 left, 3 above, 4 below; anything else = not said), 3 reserved, offset i32 along the shared edge in the first monitor's points ([below](#two-monitors-on-one-pc-screensmd-s6)). A Mac before S2 reads the first 8 bytes, one before S6 the first 20. Sent after PAIR_ACCEPT and whenever it changes (F4, another monitor, a new display mode or scale, the monitors rearranged) | yes |
| 0x91 | CURSOR_SHAPE | Mac → PC | pointer image, when it changes (below) | yes |
| 0x92 | CURSOR_POSITION | Mac → PC | 12 bytes: x, y (f32, 0…1 across the video), flags u32 (bit 0: visible) | yes |
| 0x93 | DISPLAY_STATE | Mac → PC | 68 bytes: where the display is while this PC waits ([below](#more-than-one-pc-devicesmd-d4)); from S2 on also who uses the mouse and keyboard while this PC shows a screen of its own, and that the Mac is full ([below](#a-screen-for-each-pc-screensmd-s2)). From D4 on | yes |
| 0x94 | TAKE_DISPLAY | PC → Mac | — : move the display here (the user pressed Enter). From D4 on | yes |
| 0x95 | PERMISSIONS | Mac → PC | 8 bytes: flags u32 (bit 0 mouse and keyboard, bit 1 clipboard), reserved u32 ([below](#what-each-pc-may-do-devicesmd-d6)). From D6 on | yes |
| 0x96 | ACCESS | Mac → PC | 4 bytes: state u8 (1 = the Mac's user is asked whether this PC may connect, 2 = not allowed: the connection closes, 3 = the Mac's user stopped this PC's screen: the connection closes, only to a PC with feature bit 8, SCREENS.md S5), 3 reserved. From D6 on | yes |
| 0x97 | FORGOTTEN | Mac → PC | — : the Mac removed this PC (the connection closes). From D6 on | yes |
| 0x98 | CONTROL_REQUEST | PC → Mac | — : this PC's user pressed F9: the Mac's mouse and keyboard, please ([below](#one-pc-controls-the-others-watch-screensmd-s3)). From SCREENS.md S3 on, only to a Mac that sent CONTROL_STATE | yes |
| 0x99 | CONTROL_STATE | Mac → PC | 68 bytes: who has the Mac's mouse and keyboard, and what became of F9 ([below](#one-pc-controls-the-others-watch-screensmd-s3)). From S3 on, only to a PC with feature bit 6 that shows a screen | yes |
| 0x9A | SCREEN_LIST | Mac → PC | 4 + 76 per screen: the screens this PC may show instead of its own ([below](#watching-another-screen-screensmd-s4)). From SCREENS.md S4 on, only to a PC with feature bit 7 that shows a screen | yes |
| 0x9B | WATCH_REQUEST | PC → Mac | 8 bytes: show that screen here, 0 = this PC's own. Only to a Mac that sent SCREEN_LIST | yes |
| 0x9C | WATCH_STATE | Mac → PC | 72 bytes: the screen this PC shows, and what became of its request | yes |
| 0x9D | SCREEN_WATCHERS | Mac → PC | 4 + 64 per name: who watches this PC's screen | yes |
| 0x40 | VIDEO_FRAME | Mac → PC (UDP) | one encrypted datagram: the whole frame | yes |
| 0x41 | VIDEO_FRAGMENT | Mac → PC (UDP) | encrypted: fragment header (frame no. u32, index u16, total u16) + data | yes |
| 0x42 | VIDEO_PARITY | Mac → PC (UDP) | encrypted: parity header (below) + XOR of a group of fragments. Only when asked for (RECEIVER_CAPS bit 1) | yes |
| 0xFF | DISCONNECT | both | — . From D8 on the PC sends it when its user ends the session (quit, F6, another Mac): the Mac keeps nothing for it ([below](#several-devices-devicesmd-d8)) | after auth |

Before authentication the Mac accepts only HELLO, KEY_REVEAL, PAIR_CONFIRM, PING, PONG and
DISCONNECT, and the PC only the handshake messages, PING, PONG and DISCONNECT. From D9 on
anything else before authentication closes the connection ([below](#before-the-proof-devicesmd-d9)).
After authentication anything unencrypted closes the connection. The one exception is a PONG that
was already in flight.

### Before the proof (DEVICES.md D9)

| | From the PC, before its proof (the Mac checks) | From the Mac, before its proof (the PC checks) |
|---|---|---|
| allowed | HELLO, KEY_REVEAL, PAIR_CONFIRM, PING, PONG, DISCONNECT | KEY_EXCHANGE, PAIR_ACCEPT, PAIR_REJECT, PING, PONG, DISCONNECT |
| anything else (another type, an unknown one, one flagged encrypted) | closes the connection; counts as a failed handshake for that address | closes the connection |
| size | at most 4 KB; KEY_REVEAL exactly 65 bytes, PAIR_CONFIRM exactly 32 | at most 4 KB |
| a second HELLO | closes the connection | — |

Each side also *sends* only these types unencrypted (`MessageRules` in `Protocol.swift`,
`AllowedBeforeProof` / `PlaintextAllowed` in `Protocol.h`). Before D9 the other types were
dropped one by one, with a line in the log each; every app version sends only these types before
the proof, so nothing that works changes.

**PAIR_ACCEPT's flag.** The HMAC in PAIR_ACCEPT covers the transcript, not the newlyPaired byte
before it. From D9 on the PC decides by itself: a new pairing when it went through the code, the
stored key when it used one (KEY_EXCHANGE's mode, which led there, is in the transcript). Before,
someone in between could flip the byte and make a PC replace its working key, or keep no key
after a new pairing. A Mac still sends the byte as before; a PC that sees it differ logs it and
records it in its security events.

### HELLO (162 bytes, then the extension)

| Offset | Size | Field |
|---:|---:|---|
| 0 | 64 | receiver name, UTF-8, zero-padded: the name chosen on the PC (F7), else the computer's name. At most 63 bytes, whole characters |
| 64 | 2 | UDP port |
| 66 | 64 | device ID (random UUID, identifies a paired receiver) |
| 130 | 32 | commitment = SHA-256(PC's ephemeral public key) |
| 162 | … | extension records (from D2 on; [below](#handshake-extensions)) |

### KEY_EXCHANGE (73 bytes, then the Mac's identity)

| Offset | Size | Field |
|---:|---:|---|
| 0 | 1 | mode: 0 = new pairing, 1 = paired |
| 1 | 1 | flags: bit 0 = this Mac reads handshake extensions (set by every Mac from D2 on). 0.1.0: reserved, 0 |
| 2 | 6 | reserved |
| 8 | 65 | Mac's ephemeral P-256 public key, X9.63 uncompressed (`04 | X | Y`) |
| 73 | … | extension records: the Mac's ID and name, only when HELLO had an extension |

### Handshake extensions

Protocol 2 grew in [DEVICES.md](../DEVICES.md) D2 without a version bump: a 0.1.0 app and a
newer one still connect and pair.

An extension is a list of records: type (1 byte), length (1 byte), value. Unknown types are
skipped, and still hashed. A record cut short, a type given twice, a known type with the wrong
length, or text that is not UTF-8 make the extension invalid, and the handshake is refused.

| Type | Name | In | Value |
|---|---|---|---|
| 0x01 | app version | HELLO, KEY_EXCHANGE | UTF-8, 1–32 bytes, e.g. "0.2.0" |
| 0x02 | features | HELLO | u32: bit 0 = send the Mac's ID and name; bit 1 = this PC can wait while another shows the display (D4); bit 2 = it reads PERMISSIONS, ACCESS, FORGOTTEN and DISPLAY_STATE 4–5 (D6); bit 3 = this connection only asks to be forgotten (D6); bit 4 = it reads DISPLAY_STATE 6 and sends DISCONNECT when its user ends the session (D8); bit 5 = it says its screen's size in RECEIVER_CAPS and reads DISPLAY_STATE 7 and 8 (SCREENS.md S2); bit 6 = it asks for the Mac's mouse and keyboard with F9 (CONTROL_REQUEST) and reads CONTROL_STATE (SCREENS.md S3); bit 7 = it may watch other screens (SCREEN_LIST, WATCH_REQUEST, WATCH_STATE) and shows who watches its own (SCREEN_WATCHERS; SCREENS.md S4); bit 8 = it reads ACCESS 3, "the Mac's user stopped this PC's screen", and connects again only when its user asks (SCREENS.md S5); bit 9 = it can pair with the Mac's password (KEY_EXCHANGE mode 2, PASSWORD_SHARE) |
| 0x03 | Mac ID | KEY_EXCHANGE | 16 bytes, random, created once on the Mac |
| 0x04 | name | KEY_EXCHANGE | UTF-8, 1–63 bytes: the name chosen on the Mac |
| 0x05 | wanted Mac | HELLO | 16 bytes: the ID of the Mac this PC is looking for (from its list or its records; none for a typed address). From D8 on ([below](#several-devices-devicesmd-d8)) |
| 0x06 | monitor | HELLO | 1 byte: 1 = this connection shows the PC's second monitor. Left out for its first (0). Sent only to a Mac that said macFeatures bit 0 in this PC's last proven handshake. From SCREENS.md S6 on ([below](#two-monitors-on-one-pc-screensmd-s6)) |
| 0x07 | macFeatures | KEY_EXCHANGE | u32 little-endian: bit 0 = this Mac takes a PC's second monitor as a screen of its own (said only while it makes a screen for each PC); bit 1 = a new PC may pair with this Mac's password. Left out when 0. From S6 on (also in I_AM) |

**Which bytes are hashed.** Each side hashes exactly what crossed the network. The Mac hashes
the whole HELLO it received and the whole KEY_EXCHANGE it sent. The PC hashes the whole
KEY_EXCHANGE it received. If the flag (KEY_EXCHANGE byte 1, bit 0) is set, it also hashes the
whole HELLO it sent. If the flag is clear (a 0.1.0 Mac), it hashes only the first 162 bytes of
its HELLO, because that is all a 0.1.0 Mac hashes.

| PC | Mac | What happens |
|---|---|---|
| D2 or newer | D2 or newer | HELLO carries the extension; KEY_EXCHANGE sets the flag and carries the Mac's ID and name |
| D2 or newer | 0.1.0 | the Mac reads the first 162 bytes and sets no flag: no identity, the PC knows the Mac by its address and service name |
| 0.1.0 | D2 or newer | no extension: the Mac sets the flag (a 0.1.0 PC ignores it and hashes it) and sends no identity |

**Nothing can be removed unnoticed.** The flag is set even when the Mac sends no records. So a
Mac from D2 on cannot be made to look like a 0.1.0 Mac: clearing the flag changes bytes the Mac
hashed. A PC that sent an extension and gets the flag without a Mac ID stops at once. Any other
change gives the two sides different transcripts. In a new pairing the codes on the two screens
then differ; in a paired connection the Mac's proof (PAIR_ACCEPT) does not verify. The loopback
test checks all three cases through a proxy that changes the bytes on the way
([TESTING.md](TESTING.md)).

The identity is a claim until PAIR_ACCEPT verifies. Before that the PC only shows the name in the
code prompt; the code covers it. After that the PC stores the Mac's ID and name with the
pairing.

### Without discovery (DEVICES.md D7)

Nothing on the wire changes. Discovery only tells the PC where to connect; the handshake proves
which Mac answered. When multicast is blocked, the PC connects to:
- an address the user typed (IPv4 or `name.local`, optionally `:port` for a second copy);
- a paired Mac's remembered addresses: the PC stores where a Mac answered *after* it proved who it
  is (PAIR_ACCEPT), at most four per Mac, the newest first, with its port. Announced addresses
  are never stored: anyone can announce.

A Mac with several addresses (Wi-Fi and Ethernet, plus remembered ones) is tried on all of them
at once, those in one of the PC's own networks first; the first that answers wins and the others
are closed. A dead address therefore costs nothing. Names are resolved by the system each time
(DNS, mDNS).

### Bonjour TXT record

From D2 on the Mac's service carries a TXT record, so the PC can list the Mac by its chosen name
before connecting:

| Key | Value |
|---|---|
| `id` | the Mac ID: 32 hex digits |
| `name` | the name chosen on the Mac (the service name holds it too, cut to fit 63 bytes with the `ExternalDisplay-` prefix) |
| `app` | the app version |
| `proto` | the protocol version, `2` |
| `pw` | `1` when a new PC pairs with the Mac's password (a lock in the PC's list) |

It is only a hint for the list: the handshake proves who the Mac is. The PC reads keys without
regard to case, uses only the first occurrence of a key (RFC 6763), drops an `id` that is not
32 hex digits, and shows names cleaned: no control or text-direction characters, at most
63 bytes. A 0.1.0 Mac has no TXT keys and is listed by its service name. The PC keeps at most
64 announced Macs (D9): a flood of made-up ones cannot grow its list without end.

Everyone on the network sees this record while the Mac listens. Whether to offer "hide this Mac"
was decided in D9: not for now ([SECURITY.md](SECURITY.md#names-on-the-network-devicesmd-d9)).

### Loss repair (VIDEO_PARITY)

With parity asked for, every frame is sent as fragments (one fragment of one for small frames),
then *P* parity datagrams (*P* = ⌈fragments / 10⌉, 1–32). Parity *j* is the XOR of fragments *j*,
*j+P*, *j+2P*…, each zero-padded to the longest. The receiver rebuilds a group that lost exactly
one fragment.

| Offset | Size | Field |
|---:|---:|---|
| 0 | 4 | frame number |
| 4 | 2 | fragments in the frame |
| 6 | 2 | group index *j* |
| 8 | 2 | group count *P* |
| 10 | 2 | reserved |
| 12 | 4 | frame bytes (gives the last fragment's length) |
| 16 | ≤ 1,340 | XOR of the group's fragments |

A parity datagram is up to 1,408 bytes (fragments up to 1,400), still well below the 1,472 bytes
of a 1,500-byte MTU. With pacing asked for (bit 2), the Mac sends a frame's datagrams in bursts of
8, at most 250 µs apart, and within about 1 ms.

### Bitrate that follows the delay (RATE_FEEDBACK)

The PC measures each frame's one-way delay: the arrival of its first packet (PC clock) minus the
header timestamp (Mac clock, µs since the stream started). The two clocks differ by a constant, so
only changes count. The **queuing delay** is the one-way delay minus its minimum over the last
10 s: the time packets spent waiting in a queue on the way.

| Offset | Size | Field |
|---:|---:|---|
| 0 | 4 | queuing delay, µs: the median of the last 100 ms |
| 4 | 4 | kbps that arrived in the last 500 ms (fragments and parity) |
| 8 | 2 | packets lost in the last 500 ms, % ×100 |
| 10 | 1 | state: 0 normal (under 5 ms: the bitrate may rise) · 1 hold · 2 overuse (over 15 ms and not falling: lower it now) |
| 11 | 1 | frames behind the median (0: nothing arrived, no information) |
| 12 | 4 | link kbps: what arrived in the last 100 ms if no frame in that time got through without waiting 5 ms or more. The link was full, so this is what it can carry. 0 when the queue emptied |

What arrived over 500 ms is the link's capacity only when the link was full. Otherwise it is just
what the encoder produced. So the Mac cuts only on overuse with a link figure. A queue that
empties again within 100 ms (a keyframe's burst) is no reason to lower the bitrate.

The PC sends it without asking first: an older Mac ignores the type. From the first RATE_FEEDBACK
of a connection, the Mac sets the bitrate from it instead of from the loss/RTT tiers of
QUALITY_REPORT ([SMOOTHNESS.md](SMOOTHNESS.md), step 6). `--adapt=tiers` on the PC stops sending
it.

### Pointer drawn by the PC (CURSOR_SHAPE, CURSOR_POSITION)

Only after the PC set bit 0 in RECEIVER_CAPS. The Mac then captures without the pointer
([SMOOTHNESS.md](SMOOTHNESS.md), step 1). CURSOR_SHAPE is a 24-byte header plus the bitmap:

| Offset | Size | Field |
|---:|---:|---|
| 0 | 8 | shape ID (FNV-1a of the rest: the same image has the same ID) |
| 8 | 2 | width, bitmap pixels (1–256) |
| 10 | 2 | height (1–256) |
| 12 | 2 | hot spot x, from the left |
| 14 | 2 | hot spot y, from the top |
| 16 | 4 | scale (f32): stream pixels per bitmap pixel (the bitmap is drawn at 2×) |
| 20 | 4 | reserved |
| 24 | w × h × 4 | BGRA, premultiplied alpha, top row first |

CURSOR_POSITION is sent when the pointer moves on the Mac. Moves the PC's own mouse caused are
not sent back. Not visible means the pointer is on another Mac display (x = y = 0).

## Handshake

```
PC                                                       Mac
HELLO (name, port, device ID, SHA-256(eW))  ───────────▶
                                            ◀─────────── KEY_EXCHANGE (mode, eM)
KEY_REVEAL (eW)                             ───────────▶  check SHA-256(eW) = commitment
        both: Z  = ECDH(e, e')                           (32-byte x-coordinate, big-endian)
              TH = SHA-256("EXDP/2 handshake" | HELLO | KEY_EXCHANGE | KEY_REVEAL)
                   (the payloads as they crossed, extensions included: see above)
              K(label) = HKDF-SHA256(IKM = Z [| pairing key], salt = TH, info = "EXDP/2 " + label)

 new pairing: user types the 6-digit code from K("sas") into the PC; PC checks it
PAIR_CONFIRM (HMAC(K("confirm win"), TH))   ───────────▶  verify; new pairing: user clicks Pair
                                            ◀─────────── PAIR_ACCEPT (HMAC(K("confirm mac"), TH))
        everything after PAIR_ACCEPT is encrypted                  then WELCOME, START_STREAM, ...
```

- **Code:** the first 4 bytes of `K("sas")` as a big-endian u32, mod 1,000,000, written as
  6 digits.
- **The transcript joins the three payloads without their lengths** (as 0.1.0 does). Moving the
  end of HELLO to the front of KEY_EXCHANGE would leave TH unchanged, but the PC reads
  KEY_EXCHANGE by position: its flag and the Mac's key are then out of place, and the handshake
  is refused. KEY_REVEAL is exactly 65 bytes and committed to in HELLO, so nothing moves into it
  either (`SecurityTests.cpp`, `AttackTests.swift`).
- **Pairing key:** `K("pairing key")`. Both sides store it after a new pairing; it is never sent.
- **Session keys:** `K("control m2w")`, `K("control w2m")`, `K("video m2w")`.

### Device IDs, and which key for which Mac (DEVICES.md D3)

A Mac decides "paired" or "new pairing" from the device ID in HELLO alone: that is all a 0.1.0
Mac looks at. The PC keeps one record per Mac: name, ID, key, and the device ID it sends that
Mac. Two designs were compared:

| | (a) a device ID per Mac | (b) one device ID, plus a "no key for you" signal |
|---|---|---|
| Pair again with one Mac | that Mac gets a fresh device ID: it sees a new PC | needs a new HELLO record, which only Macs from D3 on would understand |
| 0.1.0 Mac | works: it only looks at the device ID | "pair again" impossible without forgetting the PC on the Mac |
| Typed address (no Mac ID before HELLO) | at most one more connection, with the right device ID | no extra connection |
| Changes on the Mac | none | the signal, and a new storage rule |

**Chosen: (a).** In its light form, the PC sends its main device ID (`device_id.dat`) to every
Mac. Only a Mac it pairs with again gets a device ID of its own, so updating needs no new
pairing. With a typed address the PC sends the main ID. If KEY_EXCHANGE then shows a Mac whose
record has its own ID, the PC connects once more with that ID.

**After KEY_EXCHANGE** (`PairingPolicy`, unit-tested):

| The Mac says | This PC | Then |
|---|---|---|
| paired | holds its key under the device ID sent | the stored key |
| paired | holds no key for it (it was forgotten here) | ask; on yes, a device ID of its own for that Mac and a new pairing |
| new pairing | holds no key for it | the code, as always |
| new pairing | holds its key | **ask first**: the Mac forgot this PC, or it is not that Mac. KEY_REVEAL is held back, so the Mac shows nothing until the user agrees |
| refuses the key (PAIR_REJECT "unknown device") | — | ask; on yes, a device ID of its own and a new pairing |

A record is never deleted on a Mac's word (DEVICES.md rule 5). The old key goes only when the new
pairing with that Mac succeeds, or when the user forgets the Mac (Delete in the list). Macs
without an ID (apps from before D2) share one record, as in 0.1.0. The 0.1.0 pairing carries
over with the update: it is tried with the Mac used last and attached to the Mac it works with.

### More than one PC (DEVICES.md D4)

Before D4 the Mac dropped its PC for any new connection, before any proof. Now every connection
has its own handshake, session and heartbeat, and one authenticated PC shows the display (the
*active* one). Only it gets the video, and only its input, clipboard, keyframe requests and
feedback are taken. A connection that has not proven who it is never touches the active one.

**Until a connection has proven who it is** (`ConnectionPolicy`, unit-tested):

| Limit | Value |
|---|---|
| HELLO | within 3 s of connecting |
| the handshake | within 10 s; a new pairing whose code is on the Mac's screen: 120 s |
| handshake messages | at most 4 KB each (after authentication: 4 MB, for the clipboard) |
| connections at once | 8. When full, the oldest one that has not sent HELLO makes room; if all 8 sent HELLO, the newcomer is refused |
| repeated failures | 5 failed handshakes from one address within 60 s: that address waits 30 s. A connection that sends nothing is not a failure: it costs little and is the first to make room |
| new pairings | only while pairing is open, one PC at a time, in order of arrival ([below](#pairing-only-when-you-ask-for-it-devicesmd-d5)) |

**Once it has proven who it is** (PAIR_CONFIRM verified, or the pairing approved):

| Who | Then |
|---|---|
| nobody shows the display | this PC shows it |
| the PC showing it, again (the same device ID: a network drop) | the new connection replaces the old one at once, as before D4 |
| another PC that can wait (HELLO feature bit 1) | PAIR_ACCEPT; it waits, authenticated, and gets DISPLAY_STATE "in use by …". It takes the display only with TAKE_DISPLAY, when its user presses Enter |
| another PC that cannot (0.1.0 to D3) | PAIR_REJECT "busy". Such a PC does not know reason 5, logs it and retries after its usual pause (1, 2, 4, 8 s) |

A PC before D4 that is new to the Mac gets "busy" right after HELLO while another PC shows the
display: no pairing request appears for a PC that could not wait once paired.

**Moving the display.** TAKE_DISPLAY from a waiting PC, or *Move back* on the Mac's notice: the
Mac sends STOP_STREAM and DISPLAY_STATE "moved to …" to the PC that had it (it stays connected;
a PC before D4 is disconnected instead and then gets "busy"), and the usual START_STREAM to the
new one. Every other waiting PC gets "in use by …" with the new name. When the active PC goes
away, the waiting ones get "free" and wait for their user's Enter. The PC that left gets the
display back if it returns first.

**DISPLAY_STATE** (68 bytes):

| Offset | Size | Field |
|---:|---:|---|
| 0 | 1 | state: 1 = in use by another PC, 2 = moved from here to another PC, 3 = free (shown nowhere), 4 = the Mac's user is asked whether it may move here, 5 = the Mac's user kept it on the other PC (4 and 5 from D6 on), 6 = kept for the PC that showed it, which lost its connection (D8; only to a PC with feature bit 4), 7 = this PC shows a screen of its own, 8 = the Mac shows all the screens it can (7 and 8 from S2 on, only to a PC with feature bit 5) |
| 1 | 3 | reserved, 0 |
| 4 | 64 | the other PC's name, UTF-8, NUL-padded, at most 63 bytes, whole characters ("" with 3). With 7: the PC whose mouse and keyboard reach the Mac ("" = this one); with 8 (and 1 from a Mac with a screen for each PC): the PCs that have the screens, "PC A, PC B" |

| PC | Mac | When another PC connects |
|---|---|---|
| D4 or newer | D4 or newer | as above |
| before D4 | D4 or newer | turned away with "busy" while another PC shows the display; it retries quietly |
| any | before D4 | the Mac drops its current PC for the new connection, as it always did |

### Pairing only when you ask for it (DEVICES.md D5)

The Mac decides at HELLO, from the device ID alone, whether a PC is known. Every decision about
an unknown PC is made there, before any code exists, so a PC that may not pair now never opens
its code prompt. (`PairingWindow` and `PairingQueue`, unit-tested.)

| Pairing is | An unknown PC's HELLO gets |
|---|---|
| closed | PAIR_REJECT "pairing closed" (6). The Mac shows no request, only a quiet line: "An unknown PC ('…' at …) tried to connect." |
| open, nobody pairing, nobody waiting | KEY_EXCHANGE: the usual pairing (the code, then *Pair*) |
| open, another PC pairing or waiting before it | PAIR_REJECT "busy" (5). The Mac remembers the order; the PC comes back (from D5 every 2 s, older receivers after their pause) and gets its turn when the PCs before it are done. A PC that does not come back within 12 s loses its place; at most 4 wait |

**Open** after *Pair a new PC…* on the Mac, for 2 minutes; on a start with no PC paired, until
the first PC pairs. **Closed** when a PC is paired, after 5 failed attempts, when the time is up,
or by the user. A failed attempt is a pairing that took its turn and ended without a pairing: a
wrong code (the PC starts over), a timeout, a dropped connection, *Not my PC*. A pairing that
started inside the window may finish after the time is up. Known PCs are not affected: they
prove their key as always.

| PC | Mac | An unknown PC while pairing is closed |
|---|---|---|
| D5 or newer | D5 or newer | "Pairing is closed on …": the PC tries nothing until its user presses Enter (after *Pair a new PC…* on the Mac) |
| before D5 | D5 or newer | it does not know reason 6, logs it and retries after its usual pause (up to 8 s): it pairs as soon as pairing opens |
| any | before D5 | every unknown PC gets a request at once, as before |

### What each PC may do (DEVICES.md D6)

Every pairing on the Mac carries what that PC may do (`DevicePermissions`, stored with the
pairing; pairings from before D6 get today's behaviour):

| Permission | Default | What the Mac does |
|---|---|---|
| mouse and keyboard | on | off: view only. INPUT_EVENT from that PC is dropped and counted |
| clipboard | on | off: CLIPBOARD from it is dropped and counted, and none is sent to it |
| connects on its own | on | off: after its proof the Mac holds it (authenticated, nothing allowed) and asks its user: *Allow* or *Not now* (no answer in 2 minutes: Not now). A reconnect within 60 s of an allowed session is not asked again |
| asks before it takes the display | off | on: its TAKE_DISPLAY makes the Mac ask its user (*Move it* / *Keep it*; no answer in 60 s: kept) |

The Mac enforces these itself; the PC is only told. A PC that announces HELLO feature bit 2
gets, inside the encrypted session:
- PERMISSIONS when it is allowed, and again at once when the Mac's user changes them;
- ACCESS 1 while it is held, ACCESS 2 when it is not allowed (then the connection closes; it
  tries again when its user presses Enter);
- DISPLAY_STATE 4 while its request for the display is asked about, 5 when it was kept;
- FORGOTTEN when the Mac's user forgets it: the connection closes at once, and the PC removes
  its own record for that Mac (the word came inside the session PAIR_ACCEPT proved).

A PC before D6 gets none of these. Asked about, it simply waits; not allowed, its connection
closes, and as it retries by itself it is not asked again for 2 minutes after a *Not now*.

**Goodbye.** When a PC forgets a Mac that is on its network, it connects once with HELLO feature
bit 3. The Mac acts only after the PC's proof (the bit is in the transcript): it removes the
pairing, sends PAIR_ACCEPT (so the PC can trust the answer), then FORGOTTEN, and closes. It
never shows the display to such a connection. A Mac that does not know the PC answers
PAIR_REJECT "unknown device"; a Mac before D6 ignores the bit (the PC notices it being taken in
and closes): the PC forgets its record in every case.

### Several devices (DEVICES.md D8)

**The Mac a PC is looking for.** A PC that knows which Mac it wants (chosen in its list, or a
paired Mac's remembered address) names it in HELLO (record 0x05). An address can belong to
another Mac by now (DHCP gave it away; the PC moved from home to the office). A Mac from D8 on
compares the record with its own ID before any other decision. When they differ it answers
PAIR_REJECT 7 "not this Mac" and shows nothing: no pairing request, no "unknown PC" line, no
failure counted. The PC then skips that address for the rest of the session and goes on with
the Mac's other addresses and discovery. It also checks the ID in KEY_EXCHANGE: a Mac without
that ID (one before D8 ignores the record; one before D2 has no ID) is not used either.

| PC | Mac at that address | When it is another Mac |
|---|---|---|
| D8 or newer | D8 or newer | PAIR_REJECT 7; the Mac shows nothing |
| D8 or newer | before D8 | the Mac goes on as before (it may show a request or a quiet line); the PC stops at KEY_EXCHANGE: the ID is not the one it wants. If the Mac refuses at HELLO instead ("pairing closed"), the PC cannot tell it from the Mac it wants |
| before D8 | any | no record: as before |

**The display kept for a PC that lost its connection.** When the PC that shows the display
loses its connection without saying DISCONNECT (its PC slept, the network dropped, the Mac
slept), the Mac keeps the display for that PC for 30 s (`ConnectionPolicy.keepForSeconds`; the
clock stops while the Mac sleeps). A PC that proves itself meanwhile waits: DISPLAY_STATE 6
with the name of the PC it is kept for (a PC without feature bit 4 gets 1, "in use by"), or
"busy" for a PC before D4. The PC it is kept for shows it again when it is back, whichever PC
was faster. So when both PCs come back together, the display stays where it was. Enter on a
waiting PC still takes it at once (TAKE_DISPLAY). After 30 s, or when the Mac's user forgets
that PC or stops, the waiting PCs get 3, "free". A PC whose user quits sends DISCONNECT first:
nothing is kept, and the others get "free" at once. It then closes its sending side (FIN) and
reads until the Mac closes (at most half a second): a socket closed with unread data sends a
reset instead, and a reset can make the Mac drop the DISCONNECT it has not read yet. The Mac reads
a message that arrives together with the end of the stream before it counts the connection as
closed.

**Names.** DISPLAY_STATE carries the other PC's name as the Mac shows it. When two paired PCs
share a name, the Mac adds the start of the device ID: "Office PC · 3f2a" (still at most
63 bytes). A PC named like the one in the message says "another PC named ‘Office PC’ (3f2a)".

**Ports.** The Mac listens on the first free TCP port of ten from its usual one; the Bonjour
service announces it, and the window shows it for a typed address. The PC binds its UDP port
exclusively (no other program can share it, as SO_REUSEADDR allowed before D8), the first free
one of ten from 9877, then any; HELLO's UDP port field tells the Mac, as it always has. Each
side logs which program holds its usual port.

### Several PCs at once (SCREENS.md): what each step adds

Every step is told apart by a HELLO feature bit; a Mac treats a PC without it exactly as before,
and a PC that has it, talking to a Mac from before the step, simply never gets the new messages.

| Bit | Step | The PC… | Messages |
|---|---|---|---|
| 5 | S2, a screen for each PC | says its screen's size, reads "own screen" and "full" | RECEIVER_CAPS bytes 8–19, DISPLAY_STATE 7 and 8 |
| 6 | S3, one PC controls | asks for control with F9 | CONTROL_REQUEST, CONTROL_STATE |
| 7 | S4, watch another screen | may watch other screens; its own may be watched | SCREEN_LIST, WATCH_REQUEST, WATCH_STATE, SCREEN_WATCHERS |
| 8 | S5, the Mac as a hub | hears that its screen was stopped on the Mac | ACCESS 3 |
| — | S6, two monitors on one PC | connects a second time for its second monitor, only to a Mac that says it takes one | HELLO record 0x06, KEY_EXCHANGE record 0x07, RECEIVER_CAPS bytes 20–27 |

S6 needs no feature bit: the second connection says what it is (record 0x06), and only to a Mac
that said it takes it (record 0x07). S7 adds nothing on the wire.

### A screen for each PC (SCREENS.md S2)

A Mac from S2 on shows up to four PCs at once, each on a screen of its own (or, as the Mac's
user chooses, one PC at a time as above). Its rules:

- **Who gets a screen.** Every PC that proves itself and is allowed (D6) gets one while fewer than
  the most screens show and the shared encoder can carry one more at 30 FPS each (ScreenPlan;
  screens kept for PCs that lost their connection count, D8). Otherwise it waits: a PC with
  feature bit 5 gets DISPLAY_STATE 8 with the names of the PCs that have the screens, one before
  S2 that can wait gets 1, "in use by PC A, PC B", one before D4 hears "busy". TAKE_DISPLAY moves
  nobody's screen; a waiting PC gets a screen by itself, in order of arrival, when one is free.
- **Its size.** A PC with feature bit 5 says its screen in RECEIVER_CAPS: pixels and scale. The
  Mac makes its screen the logical size (pixels ÷ scale, within 640×480 and 3840×2160, even
  numbers): 2880×1800 at 200 % gets 1440×900. A PC that says no size gets the size chosen on the
  Mac. A new size during a session (the window moved to another monitor) makes the screen again;
  START_STREAM says the new size. Since ROADMAP R12 the stream's size (START_STREAM) is the PC's
  pixels where that costs no frames: the screen is drawn as Retina and scaled to them (1440×900
  points streamed at 2880×1800), and the PC draws a picture of its own size 1:1. Nothing new on
  the wire: an older PC shows whatever size comes.
- **Its stream.** Each PC that shows a screen has its own video channel: its UDP port, its own
  packet and frame numbers, parity and pacing as it asked, its keyframes and bitrate. One PC's
  losses or keyframe requests touch only its own stream.
- **Who controls the Mac.** One PC at a time (the macOS licence, and the Mac has one pointer): at
  first the first one that shows a screen; from S3 on F9 moves it ([below](#one-pc-controls-the-others-watch-screensmd-s3)).
  Input and clipboard from the others are dropped and counted. The Mac tells every PC with
  feature bit 5 that shows a screen DISPLAY_STATE 7 with the name of the PC that controls (""
  for that PC itself, or when nobody does), again whenever that changes. A PC before S2 that
  reads PERMISSIONS (D6) is told "view only" while another PC controls, and its own permissions
  again once it does. When the PC that controls leaves for good, the one that has shown a screen
  longest and may control gets control; a PC that comes back is last.
- **When a PC leaves.** It said DISCONNECT, or was forgotten: its screen goes at once (the windows
  on it move to the Mac's main screen). It dropped: its screen is kept for 30 s (D8) and it shows
  it again when it is back. From S3 on control is kept for it too (above S3: control went to the
  next PC at once).

| PC | Mac | What happens |
|---|---|---|
| S2 | S2, a screen for each PC | as above |
| before S2 | S2, a screen for each PC | its own screen at the Mac's size; "view only" (D6 and newer) while another PC controls; waits as in D4 when the Mac is full |
| any | S2, one PC at a time | as in D4–D8 |
| S2 | before S2 | as in D4–D8: the Mac ignores feature bit 5 and reads only the first 8 bytes of RECEIVER_CAPS |

### One PC controls, the others watch (SCREENS.md S3)

Control is the Mac's mouse, keyboard and clipboard. One PC has it at a time; the other PCs that
show a screen watch theirs, live.

- **F9.** A PC with feature bit 6 sends CONTROL_REQUEST (no payload) when its user presses F9
  over the picture, and only to a Mac that has sent it CONTROL_STATE in this connection (a Mac
  before S3 never does). The PC counts F9 only 0.75 s after control last moved, as D4's Enter.
  The Mac answers every CONTROL_REQUEST with CONTROL_STATE. What happens is the Mac's setting for
  that PC (Paired PCs, *Mouse and keyboard*):
  - *F9 takes them*: control moves at once;
  - *F9 asks me first*: the Mac's user is asked ("‘C’ wants the mouse and keyboard (‘A’ has
    them)", *Keep them* / *Give them*); the PC hears state 3, then 1 or 4. No answer in 60 s is
    *Keep them*;
  - *never* (view only, D6): nothing moves; the Mac answers with the state as it is and records
    the refusal in its security record.
- **Free.** Control is free when nobody has it, when the PC that has it lost its connection (its
  screen is kept for it, D8: state 5 to the others), or after 2 minutes without its input (a
  setting on the Mac: 1, 2, 5, 10 minutes or never). F9 then takes it without asking, whatever
  the setting (view only still never).
- **Who has it otherwise.** The PC that has control keeps it while it shows its screen, and while
  its screen is kept for it: it has control again when it is back. When it leaves for good, or is
  made view only, the PC that has shown a screen longest and may control gets it; with none,
  nobody (state 6). One PC at a time (D4), control follows the display.
- **The Mac** moves the pointer to the middle of the screen of the PC that gets control, gives
  the keyboard focus to the front window on that screen (Accessibility API), and lets go of the
  keys and buttons the PC that had control still held. It shows "‘B’ has the mouse and keyboard
  now (from ‘A’)" with *Give back* (when F9 or the Mac's user moved it). Every move between two
  PCs is in its security record.

CONTROL_STATE (68 bytes, only to a PC with feature bit 6 that shows a screen, whenever control
changes and as the answer to each CONTROL_REQUEST):

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | state: 1 = this PC has control, 2 = the PC named has it (F9 asks), 3 = this PC asked: the Mac's user decides, 4 = the Mac's user kept it with the PC named (or did not answer), 5 = the PC named has it but lost its connection (F9 takes it), 6 = nobody has it (F9 takes it) |
| 1 | 3 | reserved (0) |
| 4 | 64 | the other PC's name as the Mac shows it, UTF-8, NUL-padded ("" with 1 and 6) |

A PC with feature bit 5 also gets DISPLAY_STATE 7 with every change, as in S2; a PC that has had
a CONTROL_STATE goes by that. A state the PC does not know is ignored.

| PC | Mac | What happens |
|---|---|---|
| S3 | S3 | as above |
| S2 (bit 5, no bit 6) | S3 | DISPLAY_STATE 7 only: control comes to it when the PC that has it leaves for good, or with *Give back*; no F9 |
| before S2 | S3 | as with an S2 Mac: "view only" (D6 and newer) while another PC controls |
| S3 | S2 | no CONTROL_STATE: F9 says "the Mac's app is older"; as with S2 otherwise |
| S3 | any, one PC at a time | CONTROL_STATE from an S3 Mac (state 1, or 6 when view only); F9 changes nothing: Enter moves the display (D4) |

### Watching another screen (SCREENS.md S4)

A PC that shows a screen of its own may show another PC's screen, or the Mac's own, instead, if
the Mac's user allows it (Paired PCs, *May watch other screens*, off by default). Its own screen
stays on the Mac meanwhile, with its windows.

- **The list.** The Mac sends SCREEN_LIST to every PC with feature bit 7 that shows a screen,
  whenever that PC's list changes (and within a second of any change). Without the right it says
  so, with no screens. The screens listed: those of the other PCs that show their own screen and
  have feature bit 7 (their users are told who watches: a PC before S4 cannot be told, so its
  screen is never listed), not a PC set to show the Mac's screen, and the Mac's own screen (id 1;
  its window says who watches). Ids are the Mac's numbers for its screens in this run.
- **Asking.** WATCH_REQUEST names an id from the list, or 0 for the PC's own screen. The Mac
  answers every request with WATCH_STATE. Without the right: state 3, and the refusal goes to the
  Mac's security record. A number it does not know, a PC that shows no screen of its own (it waits
  for room), or one PC at a time: state 6, and nothing changes.
- **The picture.** The PC's video channel then carries the other screen: START_STREAM with that
  screen's size first, then that screen's frames from its next keyframe (the Mac asks the screen
  for one at once). The frame numbering, packet sequence and encryption stay the PC's own: every
  frame is encrypted for each PC that shows it, with that PC's key. The pointer (CURSOR_SHAPE,
  CURSOR_POSITION) and SENDER_STATS follow the screen shown.
- **Who is told.** The screen's PC gets SCREEN_WATCHERS whenever its watchers change, and both
  Macs and PCs record starts, ends and refusals in their security records.
- **Control while watching.** The input of the PC that has control lands on the screen it shows.
  When that screen changes, the keys and buttons it held are let go on the old one, and the
  pointer and the keyboard focus go to the new one (as when control moves, S3).
- **Rates and keyframes.** KEYFRAME_REQ, RATE_FEEDBACK and QUALITY_REPORT count for the screen
  the PC shows. A screen's bitrate follows the slowest PC that shows it, but never goes below half
  of its own PC's (without its own PC: the fastest watcher's). A watcher below that for 5 s in a
  row is too slow (state 5): it shows its own screen again. Keyframes: at most one per 300 ms
  while several PCs show a screen; one asked for sooner comes at the end of the 300 ms.
- **The end.** The screen's PC leaves for good (or is forgotten, or did not come back in time):
  state 4 to its watchers. While its PC reconnects (D8) its screen is kept and still streams to
  them. The right switched off on the Mac: state 3 with the id it watched. Every time a watcher
  shows its own screen again it first gets START_STREAM with its own size.

SCREEN_LIST (only to a PC with feature bit 7 that shows a screen):

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | count: screens that follow (at most 16; 0 without the right) |
| 1 | 1 | flags: bit 0 = this PC may watch other screens |
| 2 | 2 | reserved (0) |
| 4 + 76 n | 4 | id (little-endian): the Mac's number for the screen; 1 = the Mac's own |
| +4 | 1 | kind: 1 = the screen of the PC named, 2 = the Mac's own screen (name: the Mac's). A kind the PC does not know ends the list there |
| +5 | 1 | state: bit 0 = its PC has the mouse and keyboard, bit 1 = this PC watches it now |
| +6 | 1 | how many PCs watch it |
| +7 | 1 | reserved (0) |
| +8 | 2 + 2 | width, height (little-endian, points) |
| +12 | 64 | name, UTF-8, NUL-padded |

WATCH_REQUEST (8 bytes): id (u32, little-endian; 0 = this PC's own screen), 4 reserved bytes.

WATCH_STATE (72 bytes, the answer to each WATCH_REQUEST and whenever the Mac changes what the PC shows):

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | state: 1 = this PC shows its own screen, 2 = it shows the screen named, 3 = it may not watch other screens (with an id: it watched that screen until the Mac's user switched the right off), 4 = the screen it watched went: its own again, 5 = too slow for that screen: its own again, 6 = no such screen now, or one PC at a time: nothing changed |
| 1 | 1 | kind of the screen named (as in SCREEN_LIST) |
| 2 | 2 | reserved (0) |
| 4 | 4 | its id (u32, little-endian) |
| 8 | 64 | its name, UTF-8, NUL-padded |

SCREEN_WATCHERS: count (1 byte: how many PCs watch this PC's screen, 0 = nobody), 3 reserved
bytes, then the first four names (64 bytes each, UTF-8, NUL-padded).

| PC | Mac | What happens |
|---|---|---|
| S4 | S4 | as above |
| before S4 (no bit 7) | S4 | no list: F6 is the list of Macs; its screen is not listed for others (its user could not be told) |
| S4 | before S4 | no SCREEN_LIST: F6 is the list of Macs, as before |
| S4 | S4, one PC at a time | a list without screens ("may not"): F6 is the list of Macs |

### The Mac as a hub (SCREENS.md S5)

*Stop this screen* in the Mac's list of screens ends a PC's session from the Mac: its screen goes
at once (not kept: its windows come to the Mac's screen) and the connection closes. A PC with
feature bit 8 first gets ACCESS 3 and shows "… stopped this PC's screen"; one with D6 and no bit 8
gets ACCESS 2 ("not allowed"), the nearest state it knows. Either way it connects again only when
its user presses Enter (as after D6's *Not now*), and then as any time before. A PC before D6
cannot be told: a connection from it within 2 minutes is closed after its proof, as it would retry
at once by itself.

| PC | Mac | What happens |
|---|---|---|
| S5 | S5 | ACCESS 3, "stopped", Enter connects again |
| D6–S4 (no bit 8) | S5 | ACCESS 2, "not allowed", Enter connects again |
| before D6 | S5 | closed; turned away after its proof for 2 minutes |
| S5 | before S5 | nothing new: the Mac has no *Stop this screen* |

*Give the mouse and keyboard to …* moves control as CONTROL_STATE describes (S3), with "given on
this Mac" in the Mac's security record. Nothing else in S5 crosses the network.

### Two monitors on one PC (SCREENS.md S6)

F10 on a PC with two monitors shows a second screen of the Mac on its other monitor. The PC makes
a **second connection** to the same Mac, with the same device ID and key, and says in HELLO
(record 0x06 = 1) that it shows its second monitor. On the Mac it is a screen of its own ("PC A ·
2"; internally the device ID with "#2"), counted against the limit like any screen; the
connection does not replace the PC's first one, and a connection of the same monitor again
replaces only that one (a network drop). Rights, the mouse and keyboard, pairing and *Paired PCs*
stay per PC:

- **Control covers both screens.** CONTROL_STATE goes to both connections; input from either is
  taken while the PC has control, each on the screen it came from, so the pointer and a dragged
  window cross from one to the other. F9 on either asks for control for the PC. Clipboard text
  goes over the first monitor's connection only.
- **Where it is.** The second connection's RECEIVER_CAPS says on which side of the first monitor
  it is and where along that edge (bytes 20–27), again when the monitors are rearranged. The Mac
  puts that screen there; when another display is in that spot, it moves the two screens together
  past its other displays, keeping them side by side.
- **Watching.** Another PC may watch either of the PC's screens; a PC's own two screens are not
  in its own list (SCREEN_LIST).
- **Only to a Mac that takes it.** A Mac before S6 would take the second connection for the same
  PC connecting again and let it replace the first, again and again. So the PC opens it only when
  the Mac said macFeatures bit 0 in the first connection's **proven** KEY_EXCHANGE. A Mac says it
  only while it makes a screen for each PC. When the Mac's user goes to one PC at a time, the
  second monitor's connection gets DISCONNECT (and stays away; the PC does not ask again in that
  connection), and the first keeps its screen. A second monitor's connection that arrives anyway
  is sent DISCONNECT after its proof, without touching the first. The Mac closes such a connection
  a second after DISCONNECT unless the PC hung up first: closing with unread data would reset the
  connection and the PC would lose the DISCONNECT.

| PC | Mac | What happens |
|---|---|---|
| S6 | S6, a screen for each PC | F10: a second screen beside the first |
| S6 | S6, one PC at a time | no record 0x07: F10 says the Mac shows one PC at a time |
| S6 | before S6 | no record 0x07: no second connection; F10 says the Mac's app is older or shows one PC at a time |
| before S6 | S6 | one connection, as before (records 0x07 skipped) |

### Pairing with the Mac's password

When the Mac's user set a password (Settings), a new PC whose HELLO says feature bit 9 gets
KEY_EXCHANGE mode **2** — unless the Mac's user just clicked *Pair a new PC…*, which means a code.
It is CPace, a password-authenticated key exchange, inside the handshake above:

```
w   = PBKDF2-HMAC-SHA256(password, "EXDP/2 password" | Mac ID, 200,000 rounds, 32 bytes)
G   = RFC 9380 encode_to_curve(w | TH), P256_XMD:SHA-256_SSWU_NU_, DST "EXDP/2-password-P256_XMD:SHA-256_SSWU_NU_"
PC                                                        Mac
KEY_REVEAL (eW), PASSWORD_SHARE (A = x(a·G))  ─────────▶
                                              ◀───────── PASSWORD_SHARE (B = x(b·G))
        both: K = x(a·b·G)    TH' = SHA-256("EXDP/2 password" | TH | A | B)
              keys as above, with IKM = Z | K and salt = TH'
PAIR_CONFIRM (HMAC(K("confirm win"), TH'))    ─────────▶  wrong: PAIR_REJECT 8
                                              ◀───────── PAIR_ACCEPT (HMAC(K("confirm mac"), TH'))
```

- The password never crosses the network. Shares are x-coordinates only (a point is lifted with
  either y: the result's x is the same); a share that is no point of the curve ends the handshake.
- Someone who listens learns nothing to test guesses with. Someone pretending to be the Mac, or
  the PC, tests one guess per attempt. The Mac counts wrong ones from all PCs together: five, then
  none for a minute, then 5, 15 and 60 minutes (PAIR_REJECT 9 meanwhile); a right one, or a day
  without, starts afresh.
- After PAIR_ACCEPT both sides keep K("pairing key") as after any pairing: the password is asked
  for once. Spaces around a password do not count; the Mac keeps only `w` (a 0600 file).
- A PC that has no password to give yet hangs up on KEY_EXCHANGE mode 2, asks its user, and
  connects again: no connection waits for typing.
- Vectors: `PasswordTests.swift` and `SecureChannelTests.cpp` check the same values, computed a
  third time by an independent script; RFC 9380's own vectors check the map.

### WHO and I_AM

A PC that lists Macs where its own network's discovery does not reach (other networks, through
Tailscale: `tailscale status --json` names the Macs online) asks each one WHO on a connection of
its own, before any handshake. The Mac answers I_AM — what its Bonjour announcement would say — and
the PC hangs up; nothing shows on the Mac. Like an announcement it is only a hint for the list: the
handshake proves who the Mac is. A Mac app before WHO ends that connection (an unknown message
before the proof), and the PC asks it again only after ten minutes.

## Encryption (AES-256-GCM)

Nonce = 4 zero bytes | counter (u64, **big-endian**). Every key has its own counter, and a counter
value is never reused with the same key.

| Channel | Format | Associated data | Counter |
|---|---|---|---|
| TCP | header \| ciphertext \| tag (16) | the 28-byte header (CRC 0) | implicit: messages sent in this direction so far |
| UDP | header \| counter (8) \| ciphertext \| tag (16) | header \| counter | explicit, never reset during a session |

- **Replay protection (UDP):** the receiver accepts each counter once, within a 64-packet window
  (RFC 4303 style). The window advances only after the tag has verified.
- **Datagram size:** 28 + 8 + 16 + 8 + 1,340 = 1,400 bytes at most, under the usual 1,500-byte
  MTU with room for IP/UDP headers and VPNs.

## Video payload

The reassembled frame is:
```
FrameTimingPrefix (40 bytes, when flag bit 1) | H.264 Annex B access unit
```
Prefix fields (u32 frame number, u32 flags, then u64 µs on the Mac clock):

| Field | Meaning |
|---|---|
| frame no. | frame number |
| flags | bit 0: the capture time is real |
| capture | when the frame was on the Mac's screen |
| encode start | handed to VideoToolbox |
| encode end | encoder output |
| send | packetization started |

Keyframes start with SPS and PPS. The SPS's VUI states the colours: full-range BT.709 from the
Mac app (since smoothness step 4). The receiver reads range and matrix from it, so a
video-range stream also shows correctly. They come at the start of a stream, after a KEYFRAME_REQ, and
once a minute. Frame numbers are consecutive, so the receiver notices a missing frame and asks for
a keyframe.

## Versioning

- The version byte is checked on every message.
- Version 2 is not compatible with version 1 (the encryption and the handshake changed).
- The receiver shows "the Mac app and this receiver are different versions — update both"
  instead of retrying quickly.
- Layout changes need a version bump and matching tests on both sides.
- New message types do not: both sides ignore types they don't know, and a feature that needs
  new messages is only used once the other side asked for it (RECEIVER_CAPS).
- New handshake records do not either ([handshake extensions](#handshake-extensions)): unknown
  types are skipped and still hashed. A new record that matters for security needs its own
  feature bit, so that a peer that cannot read it is not asked for it.
