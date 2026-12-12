// =============================================================================
// TailnetFinder.cpp — Ask Tailscale, then each Mac
// =============================================================================

#include "App/TailnetFinder.h"
#include "App/Log.h"
#include "Discovery/TailscaleStatus.h"
#include "Network/HandshakeExtension.h"
#include "Network/Protocol.h"
#include "Network/WhoProbe.h"

#include <Windows.h>

#include <algorithm>
#include <chrono>

namespace {

constexpr int kEverySeconds = 10;
constexpr int kStatusTimeoutMs = 4000;
constexpr int kWhoTimeoutMs = 2500;
constexpr size_t kMaxOutput = 4 * 1024 * 1024;
/// A Mac app from before WHO counts each as a failed handshake: asked rarely
constexpr int kOldMacSeconds = 600;

/// What a console program prints, without a window; false when it did not run
/// to its end in time
bool OutputOf(const std::wstring& program, const std::wstring& arguments, std::string& out, const std::atomic<bool>& stop) {
    SECURITY_ATTRIBUTES inherit{ sizeof(inherit), nullptr, TRUE };
    HANDLE read = nullptr, write = nullptr;
    if (!CreatePipe(&read, &write, &inherit, 0)) return false;
    SetHandleInformation(read, HANDLE_FLAG_INHERIT, 0);
    STARTUPINFOW start{};
    start.cb = sizeof(start);
    start.dwFlags = STARTF_USESTDHANDLES;
    start.hStdOutput = write;
    std::wstring line = L"\"" + program + L"\" " + arguments;
    PROCESS_INFORMATION process{};
    const BOOL started = CreateProcessW(program.c_str(), &line[0], nullptr, nullptr, TRUE, CREATE_NO_WINDOW, nullptr,
                                        nullptr, &start, &process);
    CloseHandle(write);
    if (!started) {
        CloseHandle(read);
        return false;
    }
    const ULONGLONG until = GetTickCount64() + kStatusTimeoutMs;
    bool ended = false;
    char buffer[16384];
    for (;;) {
        DWORD available = 0, got = 0;
        if (!PeekNamedPipe(read, nullptr, 0, nullptr, &available, nullptr)) {   // closed: it has ended
            ended = true;
            break;
        }
        if (available > 0) {
            if (!ReadFile(read, buffer, (std::min)(available, static_cast<DWORD>(sizeof(buffer))), &got, nullptr)) break;
            out.append(buffer, got);
            if (out.size() > kMaxOutput) break;
            continue;
        }
        if (GetTickCount64() > until || stop.load()) break;
        Sleep(20);
    }
    if (!ended) TerminateProcess(process.hProcess, 1);
    CloseHandle(read);
    CloseHandle(process.hThread);
    CloseHandle(process.hProcess);
    return ended;
}

} // namespace

std::wstring TailscaleProgram() {
    for (const wchar_t* variable : { L"ProgramW6432", L"ProgramFiles" }) {
        wchar_t folder[MAX_PATH] = {};
        const DWORD length = GetEnvironmentVariableW(variable, folder, MAX_PATH);
        if (length == 0 || length >= MAX_PATH) continue;
        const std::wstring program = std::wstring(folder) + L"\\Tailscale\\tailscale.exe";
        if (GetFileAttributesW(program.c_str()) != INVALID_FILE_ATTRIBUTES) return program;
    }
    return {};
}

TailnetFinder::TailnetFinder() {
    const std::wstring program = TailscaleProgram();
    if (program.empty()) {
        state_.store(static_cast<int>(NetworkFacts::Tailscale::NotInstalled));
        return;
    }
    thread_ = std::thread(&TailnetFinder::run, this, program);
}

TailnetFinder::~TailnetFinder() {
    stop_.store(true);
    if (thread_.joinable()) thread_.join();
}

std::vector<FoundMac> TailnetFinder::found() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return found_;
}

void TailnetFinder::run(std::wstring program) {
    std::map<std::string, ULONGLONG> oldMacs;   // address → not asked before
    size_t lastCount = 0;
    while (!stop_.load()) {
        std::string json;
        std::vector<FoundMac> macs;
        NetworkFacts::Tailscale state = NetworkFacts::Tailscale::Off;   // no answer: its service does not run
        if (OutputOf(program, L"status --json", json, stop_)) {
            switch (ParseTailscaleBackend(json)) {
                case TailscaleBackend::Running:    state = NetworkFacts::Tailscale::On; break;
                case TailscaleBackend::NeedsLogin: state = NetworkFacts::Tailscale::SignedOut; break;
                default:                           state = NetworkFacts::Tailscale::Off; break;
            }
            for (const TailscaleMac& machine : ParseTailscaleStatus(json)) {
                if (stop_.load()) return;
                auto old = oldMacs.find(machine.address);
                if (old != oldMacs.end() && GetTickCount64() < old->second) continue;
                exdp::MacIdentity who;
                const WhoAnswer answer = AskWho(machine.address, exdp::TCP_PORT, kWhoTimeoutMs, who);
                if (answer == WhoAnswer::OldMac) oldMacs[machine.address] = GetTickCount64() + kOldMacSeconds * 1000ull;
                if (answer != WhoAnswer::Mac) continue;
                FoundMac mac;
                mac.displayName = exdp::SanitizeName(who.name.empty() ? machine.machine : who.name);
                mac.name = "ExternalDisplay-" + mac.displayName;   // as its announcement would call it
                mac.id = exdp::MacIdToHex(who.id);
                mac.address = machine.address;
                mac.addresses = { machine.address };
                mac.port = exdp::TCP_PORT;
                mac.password = (who.features & exdp::MAC_FEATURE_PASSWORD) != 0;
                mac.elsewhere = true;
                macs.push_back(mac);
            }
        }
        if (macs.size() != lastCount) {
            lastCount = macs.size();
            LOG_INFO("Discovery") << "Macs sharing their screen through Tailscale: " << macs.size();
        }
        if (static_cast<int>(state) != state_.load()) {
            LOG_INFO("Discovery") << "Tailscale on this PC: " << (state == NetworkFacts::Tailscale::On ? "connected"
                : state == NetworkFacts::Tailscale::SignedOut ? "signed out" : "not connected");
            state_.store(static_cast<int>(state));
        }
        {
            std::lock_guard<std::mutex> lock(mutex_);
            found_ = std::move(macs);
        }
        for (int i = 0; i < kEverySeconds * 10 && !stop_.load(); i++) Sleep(100);
    }
}
