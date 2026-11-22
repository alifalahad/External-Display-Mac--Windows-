# Security

## What is protected, and from whom

**Threat model:** an attacker on the same network (café, office, home Wi-Fi with guests). They
can read, inject, modify, replay and drop traffic, and can run their own copy of either app.

| Goal | How |
|---|---|
| Nobody else sees the screen | Every video packet is AES-256-GCM encrypted with per-session keys |
| Nobody else injects mouse, keyboard or clipboard | Control messages are encrypted and authenticated; before authentication the Mac ignores everything except the handshake |
| Only paired receivers connect | New receivers need the Mac user's approval and the verification code; paired receivers prove they hold the pairing key |
| Trust per PC, not all or nothing (D6) | Each paired PC may or may not use the mouse and keyboard and the clipboard; it may connect on its own or need an *Allow*; it may take the display or need a *Move it*. The Mac enforces this and drops (and counts) what a PC may not send. Forgetting a PC disconnects it at once, and a new connection is announced |
| No pairing requests from strangers (D5) | An unknown device gets a request only while the Mac user opened pairing ("Pair a new PC…", 2 minutes, or until the first PC pairs on a fresh Mac). Outside that, "pairing closed" and a quiet line on the Mac, no dialog. Five failed attempts close pairing |
| A receiver connects only to the right Mac | The Mac proves the same keys back (PAIR_ACCEPT carries an HMAC) |
| A connected PC cannot be pushed out (D4) | A new connection must prove who it is before it can affect the PC that shows the display. Another paired PC then waits until its user asks; an unknown device never gets past the handshake. Unproven connections are few, short-lived, and an address that keeps failing waits |
| Pairings survive pretenders (D3) | A Mac saying "I don't know you", or asking for a new pairing although the PC holds its key, only makes the PC ask the user. The key is replaced only by a pairing that succeeds, or removed by the user |
| Devices are told apart for sure (D2) | Each Mac has a random ID. It is announced as a hint and sent in the handshake, where the transcript hash covers it; the PC trusts it only after PAIR_ACCEPT |
| No man in the middle during pairing | Hash commitment + 6-digit code, compared by the user (typed on the PC) |
| Recorded traffic stays private later | Fresh ECDH keys per connection (forward secrecy); the long-term pairing key alone does not decrypt old sessions |
| No replayed or forged video | GCM tag over header and counter; a replay window refuses repeated counters |
| Keys at rest | Windows: DPAPI (current user). Mac: owner-only file (see limitations) |
| Logs leak nothing | No keys, verification codes, keystrokes or clipboard text are ever logged |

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
   the queue (each turn needs *Not my PC*); five such turns close pairing again.
6. **Clipboard:** text sent to the other machine is visible there, by design. Turn off clipboard
   use for sensitive content.

## Reporting

Please report security problems privately to the repository owner rather than in a public issue.
