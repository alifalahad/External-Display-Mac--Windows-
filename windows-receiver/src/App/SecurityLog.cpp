// =============================================================================
// SecurityLog.cpp — The short record of security events (DEVICES.md D9)
// =============================================================================

#include "App/SecurityLog.h"
#include "App/Log.h"

#include <chrono>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>

namespace SecurityLog {
namespace {

struct Limit {
    int64_t lastMs = 0;
    int held = 0;
};

std::mutex gMutex;
std::ofstream gFile;
std::string gPath;
uint64_t gMaxBytes = kMaxFileBytes;
uint64_t gWritten = 0;
std::map<std::string, Limit> gLimits;
std::function<int64_t()> gClock;

std::filesystem::path PathFromUtf8(const std::string& utf8) {
#if defined(_WIN32)
    return std::filesystem::u8path(utf8);   // std::string paths use the ANSI code page on Windows
#else
    return std::filesystem::path(utf8);
#endif
}

int64_t NowMs() {
    if (gClock) return gClock();
    using namespace std::chrono;
    return duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
}

std::string Timestamp() {
    std::time_t t = std::time(nullptr);
    std::tm local{};
#if defined(_WIN32)
    localtime_s(&local, &t);
#else
    localtime_r(&t, &local);
#endif
    char text[32];
    std::strftime(text, sizeof(text), "%Y-%m-%d %H:%M:%S", &local);
    return text;
}

/// The file becomes "<file>.1" (replacing the one before) and a new one starts. gMutex held.
void RotateLocked() {
    std::error_code ec;
    if (gFile.is_open()) gFile.close();
    const auto path = PathFromUtf8(gPath);
    auto previous = path;
    previous += ".1";
    std::filesystem::remove(previous, ec);
    std::filesystem::rename(path, previous, ec);
    gWritten = 0;
    gFile.open(path, std::ios::app | std::ios::binary);
}

void WriteLocked(const std::string& text) {
    if (!gFile.is_open()) return;
    std::string clean = text;
    for (char& c : clean) {
        if (c == '\n' || c == '\r') c = ' ';   // one event, one line
    }
    const std::string line = Timestamp() + "  " + clean + "\n";
    if (gWritten > 0 && gWritten + line.size() > gMaxBytes) RotateLocked();   // the newest stay in the file
    if (!gFile.is_open()) return;
    gFile << line;
    gFile.flush();
    gWritten += line.size();
}

} // namespace

bool Init(const std::string& filePath, uint64_t maxBytes) {
    std::lock_guard<std::mutex> lock(gMutex);
    if (gFile.is_open()) gFile.close();
    gPath = filePath;
    gMaxBytes = maxBytes;
    gWritten = 0;
    gLimits.clear();
    if (filePath.empty()) return true;
    std::error_code ec;
    const auto path = PathFromUtf8(filePath);
    const uint64_t existing = std::filesystem::exists(path, ec) ? std::filesystem::file_size(path, ec) : 0;
    if (!ec) gWritten = existing;
    if (gWritten > maxBytes) {
        RotateLocked();
    } else {
        gFile.open(path, std::ios::app | std::ios::binary);
    }
    return gFile.is_open();
}

void Shutdown() {
    std::lock_guard<std::mutex> lock(gMutex);
    if (gFile.is_open()) gFile.close();
    gPath.clear();
}

std::string FilePath() {
    std::lock_guard<std::mutex> lock(gMutex);
    return gPath;
}

void Record(const std::string& text, bool mirror) {
    if (mirror) LOG_INFO("Security") << text;
    std::lock_guard<std::mutex> lock(gMutex);
    WriteLocked(text);
}

bool RecordEvery(const std::string& key, int64_t intervalMs, const std::string& text, bool mirror) {
    int held = 0;
    {
        std::lock_guard<std::mutex> lock(gMutex);
        const int64_t now = NowMs();
        auto it = gLimits.find(key);
        if (it != gLimits.end() && now - it->second.lastMs < intervalMs) {
            it->second.held++;
            return false;
        }
        if (it == gLimits.end() && gLimits.size() >= kMaxKeys) {
            // A flood from many addresses: forget the old keys (all of them, if need be)
            for (auto old = gLimits.begin(); old != gLimits.end();) {
                old = now - old->second.lastMs >= intervalMs ? gLimits.erase(old) : std::next(old);
            }
            if (gLimits.size() >= kMaxKeys) gLimits.clear();
        }
        Limit& limit = gLimits[key];
        held = limit.held;
        limit.lastMs = now;
        limit.held = 0;
    }
    Record(held > 0 ? text + " (and " + std::to_string(held) + " more like it before)" : text, mirror);
    return true;
}

void SetClockForTests(std::function<int64_t()> nowMs) {
    std::lock_guard<std::mutex> lock(gMutex);
    gClock = std::move(nowMs);
}

size_t TrackedKeys() {
    std::lock_guard<std::mutex> lock(gMutex);
    return gLimits.size();
}

} // namespace SecurityLog
