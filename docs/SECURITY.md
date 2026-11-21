# Security

## What is protected, and from whom

**Threat model:** an attacker on the same network (café, office, home Wi-Fi with guests). They
can read, inject, modify, replay and drop traffic, and can run their own copy of either app.

| Goal | How |
|---|---|
| Nobody else sees the screen | Every video packet is AES-256-GCM encrypted with per-session keys |
| Nobody else injects mouse, keyboard or clipboard | Control messages are encrypted and authenticated; before authentication the Mac ignores everything except the handshake |
| Only paired receivers connect | New receivers need the Mac user's approval and the verification code; paired receivers prove they hold the pairing key |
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
  (`IdentityTests.swift`) and by Windows (`SecureChannelTests.cpp`, `IdentityTests.cpp`).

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
