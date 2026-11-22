#pragma once
// =============================================================================
// SecurityLog.h — The short record of security events (DEVICES.md D9)
// =============================================================================
// security.log next to receiver.log: one line per event, 256 KB at most (then
// it becomes security.log.1). F8 names the file. receiver.log has its own line
// for each (mirror: the line goes there too, as [Security], where it had none).
//
//   paired · connected · the Mac did not prove its keys · not the Mac this PC
//   looks for · the handshake changed on the way · the Mac refused this PC's
//   key · a Mac that asks for a new pairing although this PC holds its key ·
//   forgotten (by this PC's user, by the Mac) · permissions · the display moved
//
// Names, short IDs and addresses only: never keys, codes, clipboard text or
// keystrokes. What a device on the network can repeat as often as it likes is
// written at most once per interval for its key, with the number held back.
// Portable C++ (no Windows headers): unit-tested on any OS.
// =============================================================================

#include <cstddef>
#include <cstdint>
#include <functional>
#include <string>

namespace SecurityLog {

constexpr uint64_t kMaxFileBytes = 256 * 1024;
constexpr size_t kMaxKeys = 256;   // rate-limit keys kept at most (they can name addresses)

/// Start writing to `filePath` (UTF-8; "" = nowhere). Thread-safe from here on.
bool Init(const std::string& filePath, uint64_t maxBytes = kMaxFileBytes);
void Shutdown();
std::string FilePath();

/// One event
void Record(const std::string& text, bool mirror = false);

/// An event a device on the network could repeat endlessly: at most once per
/// intervalMs for `key`. False when held back.
bool RecordEvery(const std::string& key, int64_t intervalMs, const std::string& text, bool mirror = false);

/// Tests: the clock the rate limits use, in ms (nullptr: the steady clock)
void SetClockForTests(std::function<int64_t()> nowMs);
size_t TrackedKeys();

} // namespace SecurityLog
