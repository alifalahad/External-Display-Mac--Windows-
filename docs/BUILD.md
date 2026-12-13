# Build and run

## Prerequisites

| | Mac sender | Windows receiver |
|---|---|---|
| OS | macOS 13 Ventura or later (Apple silicon recommended; tested on M2) | Windows 10 (1803+) or 11, x64 (x86 builds and runs too) |
| Tools | Xcode 15+ (Swift 5.9 package) | Visual Studio 2022+ (or Build Tools) with "Desktop development with C++"; CMake 3.20+ |
| Libraries | system only: ScreenCaptureKit, VideoToolbox, CryptoKit, Network | system only: Direct3D 11, DXGI, Direct2D, DirectWrite, Media Foundation, Winsock, CNG, DPAPI, PDH |
| Permissions | Screen Recording; Accessibility (for mouse and keyboard from the PC) | Firewall: allow the receiver on private networks (the receiver as a program: its UDP port is 9877, or the next free one when another program has that; mDNS 5353) |

No third-party dependencies on either side.

## Mac

**Xcode:** open `mac-sender/Package.swift`, choose the **ExternalDisplay** scheme and press ⌘R.
For measurements use Release (Product → Scheme → Edit Scheme → Run → Build Configuration).

**Permissions that last:** macOS remembers Screen Recording and Accessibility by the app's
signature, and Xcode signs a package's app ad hoc, a new signature with every build: after a
change, System Settings showed the app switched on, but it no longer applied. The shared scheme
(`mac-sender/.swiftpm/xcode/xcshareddata/xcschemes/ExternalDisplay.xcscheme`) therefore signs each
Debug build again with this Mac's **Apple Development** certificate (`tools/sign-dev-build.sh`;
Xcode → Settings → Accounts makes one), which stays the same from build to build. Its output:
`$TMPDIR/exdp-sign-dev-build.log`. Once, when you first build with it: remove the old
**ExternalDisplay** entries under Accessibility and Screen Recording (−) and allow it again when
asked; after that, builds keep both.

**Command line:**
```bash
cd mac-sender
xcodebuild -scheme ExternalDisplay -configuration Release -destination 'platform=macOS' build
```
(`swift build` works too on a standard machine. If the compiler complains about headers in
`/usr/local/include`, another toolchain's headers are in the way: use `xcodebuild`.)

**First run:**
1. Allow Screen Recording when asked, then *Check Again*.
2. Add the app under System Settings → Privacy & Security → **Accessibility**, then restart it.
   Without this, clicks and keys from the PC are ignored.
3. Click **Start**; arrange the PCs' screens in System Settings → Displays once they connect.

**A second copy, as "another Mac" for testing** ([DEVICES.md](../DEVICES.md) D2):
`tools/second-mac.sh` builds `dist/External Display.app` the first time (again with `--build`
after code changes) and starts it with `--instance=2`. The copy has its own ID, name ("… (copy
2)"), pairings, TCP port 9886 and log (`sender-2.log`).

## Windows

Use **"x64 Native Tools Command Prompt for VS"**. The plain "Developer Command Prompt" builds
**32-bit** binaries. Those work, but a 64-bit build is what is tested and benchmarked, and its
crash reports include stack traces.

```bat
cd windows-receiver
cmake -B build
cmake --build build --config Release
.\build\ExternalDisplayReceiver.exe
```

- Always `--config Release`. Without it, Visual Studio's generator builds Debug, which is several
  times slower and lands in `build\Debug\`. A Release build lands in `build\` with every generator.
- If a build fails after pulling, delete the `build` folder and run the commands again.

### Command line

```
ExternalDisplayReceiver.exe [mac-ip[:port]] [options]
  (no IP)                         find the Mac on the network (remembers the last one)
  mac-ip:port                     a Mac app on another port, e.g. a second copy: 192.168.1.5:9886
  --gpu=high|low|default          GPU on hybrid laptops (also used for decoding)
  --renderer=full|compatible|software
                                  start lower in the renderer fallback chain
  --bench=SECONDS                 benchmark from the first frame, write bench-*.csv/txt, exit
  --log=trace|debug|info|warning|error   detail in receiver.log (default info)
  --verbose                       same as --log=debug
  --console                       also show the log in a console window
  --test-pattern                  no network: animated test pattern (GPU check)
  --cursor=local|video            pointer drawn on this PC (default) or in the video (F4 switches)
  --present=vsync|immediate       present on the next refresh (default) or at once: may tear,
                                  up to one refresh sooner (F5 switches)
  --fec=on|off                    parity packets: lost packets are rebuilt (default on)
  --pacing=on|off                 the Mac spreads each frame's packets over ~1 ms (default on)
  --simulate-loss=PERCENT[:BURST] drop incoming packets on purpose, to test the repair
                                  (e.g. 1, or 2:4 for 2 % in bursts of 4)
  --adapt=delay|tiers             the bitrate follows the delay on the way (default) or the
                                  older loss/RTT tiers, to compare
  --simulate-link=KBPS[:QUEUEMS]  a narrow link with a queue in front of the receiver, to test
                                  --adapt (e.g. 8000: 8 Mbps with a 200 ms queue)
  --max-fps=N                     ask the Mac for at most N frames per second (default: this
                                  screen's refresh rate; the Mac streams 120 at most)
```

Files next to the exe:

| File | Content |
|---|---|
| `receiver.log` | the log (rotated at 5 MB) |
| `pairing.dat` | the pairing key, DPAPI-encrypted |
| `device_id.dat` | this receiver's ID |
| `receiver-settings.txt` | the last Mac used |
| `receiver-crash.txt/.dmp` | written after a crash |

## Packages for others

For people who don't have Xcode or Visual Studio ([INSTALL.md](INSTALL.md) is their guide).

### A release on GitHub

Push a version tag; GitHub builds both apps on its own machines (the workflow in
[.github/workflows/release.yml](../.github/workflows/release.yml)) and publishes a release with
the Mac's .dmg, the Windows installer (`-Setup.exe`) and the Windows .zip:

1. The version is in `windows-receiver/CMakeLists.txt` (`project(... VERSION x.y.z)`; both apps
   take it from there). Change it, commit, push.
2. `git tag vx.y.z && git push origin vx.y.z`
3. Watch the Actions tab on GitHub (about 10 minutes); the files appear under Releases. The text
   there is [RELEASE_NOTES.md](RELEASE_NOTES.md).

To try it first without a release: Actions → Release → *Run workflow*; the files are attached to
that run. A wrong tag is removed with `git push origin :refs/tags/vx.y.z` (and the release
deleted on GitHub).

If a job fails, open the run: a failing Mac build shows the command that failed and the
compiler's errors at the top of the run's page (make-app.sh writes them there; the full log
opens from the job). The Mac app is built on GitHub's Xcode 27 image (`runs-on: xcode-27`)
with its newest stable Xcode: the Xcode the app is made with. The standard `macos-latest` has an
older Xcode, which could not build it (1.1.1, 1.1.2).

**Adding the Windows files to a release by hand**, from the Windows PC (in a Developer Command
Prompt for Visual Studio, in the repository's folder). Once, the GitHub command line:
`winget install --id GitHub.cli`, then `gh auth login` (GitHub.com, HTTPS, log in with a
browser). Then:

```bat
git pull
powershell -ExecutionPolicy Bypass -File packaging\windows\make-zip.ps1
"%ProgramFiles(x86)%\Inno Setup 6\ISCC.exe" /DAppVersion=1.1.4 packaging\windows\installer.iss
:: the release exists (the tag was pushed): add or replace the two files
gh release upload v1.1.4 dist\ExternalDisplayReceiver-1.1.4-win64.zip dist\ExternalDisplay-1.1.4-Setup.exe --clobber
:: no release yet: make it, with the notes, from these two files
gh release create v1.1.4 dist\ExternalDisplayReceiver-1.1.4-win64.zip dist\ExternalDisplay-1.1.4-Setup.exe --title "External Display 1.1.4" --notes-file docs\RELEASE_NOTES.md
```

The Mac's .dmg the same way from the Mac (`packaging/mac/make-app.sh`, then
`gh release upload v1.1.4 dist/ExternalDisplay-1.1.4.dmg --clobber`; `brew install gh` once).
Without the command line: the release on GitHub → ✎ (Edit) → drop the files into *Attach
binaries* → *Update release*.

### By hand


```bash
# Mac → dist/ExternalDisplay-<version>.dmg (Apple Silicon and Intel)
packaging/mac/make-app.sh
# Only the app, for tools/second-mac.sh → dist/External Display.app
packaging/mac/make-app.sh --app-only
```
```bat
:: Windows, in the x64 Native Tools Command Prompt (not plain PowerShell), from the repository
:: folder (not windows-receiver) → dist\ExternalDisplayReceiver-<version>-win64.zip
powershell -ExecutionPolicy Bypass -File packaging\windows\make-zip.ps1
:: then, with Inno Setup 6 installed → dist\ExternalDisplay-<version>-Setup.exe
"C:\Program Files (x86)\Inno Setup 6\ISCC.exe" /DAppVersion=1.1.4 packaging\windows\installer.iss
```

- **Signing the Mac app, so that updates keep its permissions:** make one certificate, once,
  and keep it: `packaging/mac/make-signing-certificate.sh` (a self-signed "External Display"
  certificate for 20 years, in `~/ExternalDisplay-signing`; no paid account). Add the two GitHub
  secrets it prints (`MAC_SIGNING_P12`, `MAC_SIGNING_P12_PASSWORD`): every release is then signed
  with it, and an update keeps Screen Recording and Accessibility. By hand:
  `EXDP_SIGN_IDENTITY="External Display" packaging/mac/make-app.sh` after importing it (the
  script prints how). Without it the app is signed ad hoc (the workflow warns): after each update
  macOS asks for both again — the app resets its old entries itself (`PermissionRefresh.swift`),
  so one switch each allows it. A Developer ID certificate works the same way.
- **Not notarized:** the Mac app's first start needs *Open Anyway* in System Settings → Privacy &
  Security. The Windows exe is unsigned, so SmartScreen asks once (*More info* → *Run anyway*).
  Removing those steps needs an Apple Developer ID with notarization and a Windows code-signing
  certificate ([SMOOTHNESS.md](SMOOTHNESS.md), N5).
- **What the exe needs:** the C++ runtime is linked into it, so it runs without Visual Studio or
  the Visual C++ Redistributable.
- **If the PowerShell script does not run:** build Release in `windows-receiver`, then zip
  `build-release\ExternalDisplayReceiver.exe` together with `docs\INSTALL.md`:
  `cmake -B build-release -DCMAKE_BUILD_TYPE=Release` and
  `cmake --build build-release --config Release`.
- **Your own files stay out:** both packages are built from scratch, so none of your pairings or
  logs are in them.
- **Publish them** where the README's download link points, on GitHub: the repository's
  **Releases** → **Draft a new release** → a tag such as `v0.1.0` → attach the `.dmg` and the
  `.zip` → **Publish release**. Others can only see it if the repository is public, or if they
  are added to it. Otherwise send the two files directly.

### The logo

Both apps' icons come from one drawing, `mac-sender/ExternalDisplay/App/AppIcon.swift`: a laptop in
front of a larger monitor, one wallpaper across both screens. `packaging/icon/make-icons.sh` renders
it to `packaging/mac/AppIcon.icns` (the Mac app's, put in the bundle by `make-app.sh`),
`windows-receiver/res/ExternalDisplay.ico` (16–256 px: in the `.exe`, its windows and the installer)
and `docs/images/logo.png`. The files are committed; run the script only after changing the drawing.
Run from Xcode, the Mac app has no bundle icon and shows the same drawing in the Dock itself.

## Tests

See [TESTING.md](TESTING.md).

```bash
# Mac (118 tests)
cd mac-sender && xcodebuild test -scheme ExternalDisplay -destination 'platform=macOS'
```
```bat
:: Windows (11 suites, 1,113 checks; SystemTests and SecurityTests run on Windows only)
cmake -B build -DEXDP_BUILD_TESTS=ON
cmake --build build --config Release
ctest --test-dir build -C Release
```

## Updating from protocol v1

Both apps must be the same version. The first start of version 2 deletes the old pairings
(see [SECURITY.md](SECURITY.md)). Pair once again: the code is shown on the Mac, typed on the PC,
and confirmed with **Pair** on the Mac.
