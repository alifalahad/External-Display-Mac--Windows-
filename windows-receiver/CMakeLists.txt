cmake_minimum_required(VERSION 3.20)
project(ExternalDisplayReceiver VERSION 1.1.4 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Default to Release build if not specified
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

# A Release build lands in build\ with every generator. Visual Studio's own
# generator would use build\Release\, and builds Debug unless given
# --config Release. Debug builds land in build\Debug\.
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY_RELEASE ${CMAKE_BINARY_DIR})

# The C++ runtime inside the .exe: it runs on PCs without Visual Studio or the
# Visual C++ Redistributable (docs/INSTALL.md)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

# Windows subsystem app (WinMain entry point)
add_executable(${PROJECT_NAME} WIN32
    src/main.cpp
    src/App/Window.cpp
    src/App/SingleInstance.cpp
    src/App/Dpi.cpp
    src/App/CrashHandler.cpp
    src/App/Log.cpp
    src/App/SecurityLog.cpp
    src/App/Options.cpp
    src/App/Settings.cpp
    src/App/StatusText.cpp
    src/App/MacChooser.cpp
    src/App/MacFinder.cpp
    src/App/TailnetFinder.cpp
    src/App/MacAddress.cpp
    src/App/NetworkInfo.cpp
    src/App/MonitorLayout.cpp
    src/App/ReceiverApp.cpp
    src/Renderer/D3D11Renderer.cpp
    src/Performance/ClockSync.cpp
    src/Performance/PipelineMetrics.cpp
    src/Performance/SystemMonitor.cpp
    src/Network/StreamReceiver.cpp
    src/Network/UdpPort.cpp
    src/Network/WhoProbe.cpp
    src/Network/HandshakeExtension.cpp
    src/Network/FrameAssembler.cpp
    src/Network/DelayMonitor.cpp
    src/Decoder/H264Decoder.cpp
    src/Decoder/KeyframeGate.cpp
    src/Decoder/H264Sps.cpp
    src/Input/InputCapture.cpp
    src/Input/Pointer.cpp
    src/Input/PointerCursor.cpp
    src/Clipboard/ClipboardSync.cpp
    src/Discovery/MdnsMessage.cpp
    src/Discovery/ServiceTable.cpp
    src/Discovery/ServiceDiscovery.cpp
    src/Discovery/TailscaleStatus.cpp
    src/Security/PairingManager.cpp
    src/Security/PairingRecord.cpp
    src/Security/PairingStore.cpp
    src/Security/PairingPolicy.cpp
    src/Security/Crypto.cpp
    src/Security/SecureChannel.cpp
    src/Security/P256Map.cpp
    src/Security/PasswordPairing.cpp
    src/UI/PinPrompt.cpp
)

target_include_directories(${PROJECT_NAME} PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
)

# The app's icon (res/ExternalDisplay.ico, from packaging/icon/make-icons.sh): in the .exe for
# Explorer, the Start menu and the taskbar, and loaded by the windows (App/AppIcon.h). The .rc
# names it by its full path, which every resource compiler finds.
if(WIN32)
    enable_language(RC)
    set(EXDP_ICON_FILE "${CMAKE_CURRENT_SOURCE_DIR}/res/ExternalDisplay.ico")
    configure_file(res/ExternalDisplay.rc.in "${CMAKE_CURRENT_BINARY_DIR}/ExternalDisplay.rc" @ONLY)
    target_sources(${PROJECT_NAME} PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/ExternalDisplay.rc")
endif()

# Direct3D 11, DXGI, shader compiler
target_link_libraries(${PROJECT_NAME} PRIVATE
    d3d11
    dxgi
    d3dcompiler
    d2d1
    dwrite
    ws2_32
    iphlpapi
    oleaut32
    mfplat
    mfuuid
    ole32
    bcrypt
    crypt32
    dbghelp
    pdh
    psapi
    user32
    gdi32
)

# Enable UNICODE. EXDP_APP_VERSION: told to the Mac in HELLO (DEVICES.md D2)
target_compile_definitions(${PROJECT_NAME} PRIVATE
    UNICODE
    _UNICODE
    WIN32_LEAN_AND_MEAN
    NOMINMAX
    EXDP_APP_VERSION="${PROJECT_VERSION}"
)

# MSVC-specific settings. /utf-8: the sources are UTF-8 ("…", "·", arrows);
# without it MSVC reads them in the PC's code page and garbles those texts.
if(MSVC)
    target_compile_options(${PROJECT_NAME} PRIVATE /W4 /permissive- /utf-8)
    # Release builds also get a .pdb so crash reports show function names + lines
    target_compile_options(${PROJECT_NAME} PRIVATE $<$<CONFIG:Release>:/Zi>)
    target_link_options(${PROJECT_NAME} PRIVATE "$<$<CONFIG:Release>:/DEBUG;/OPT:REF;/OPT:ICF>")
endif()

# Tests (Phase 20):
#   cmake -B build -DEXDP_BUILD_TESTS=ON && cmake --build build --config Release
#   .\build\PipelineMetricsTests.exe   metrics, clock sync, benchmark files, payload layout
#   .\build\AppLogicTests.exe          options, status texts, the Mac list, logging, replay window, keyframe gate,
#                                      the second monitor (S6)
#   .\build\SecureChannelTests.exe     protocol v2 crypto against the Mac's vectors (Windows only)
#   .\build\PointerTests.exe           pointer drawn here: wire layout, scaling, rules, Windows cursor
#   .\build\DisplayTests.exe           swap chain plan, present mode, DPI awareness, stream colours
#   .\build\NetworkTests.exe           loss repair, delay monitor, network simulators
#   .\build\DiscoveryTests.exe         mDNS answers (recorded and damaged), Macs appearing and leaving, TXT records
#   .\build\IdentityTests.exe          handshake extensions, names, IDs, settings and pairing files (D2)
#   .\build\PairingTests.exe           every paired Mac: the store, the update from 0.1.0, which key when (D3)
#   .\build\SystemTests.exe            one receiver per session, the video port when another program has it (D8)
#   .\build\SecurityTests.exe          the attack checks of the threat table: handshake bytes, what may come
#                                      before the proof, logs that cannot fill the disk, the security record (D9)
#   ctest --test-dir build -C Release    all of them
option(EXDP_BUILD_TESTS "Build unit tests" OFF)
if(EXDP_BUILD_TESTS)
    enable_testing()
    add_executable(PipelineMetricsTests
        tests/PipelineMetricsTests.cpp
        src/Performance/ClockSync.cpp
        src/Performance/PipelineMetrics.cpp
    )
    add_executable(AppLogicTests
        tests/AppLogicTests.cpp
        src/App/Options.cpp
        src/App/StatusText.cpp
        src/App/MacAddress.cpp
        src/App/MacChooser.cpp
        src/App/MonitorLayout.cpp
        src/App/Log.cpp
        src/Decoder/KeyframeGate.cpp
    )
    add_executable(SecureChannelTests
        tests/SecureChannelTests.cpp
        src/Security/Crypto.cpp
        src/Security/SecureChannel.cpp
        src/Security/P256Map.cpp
        src/Security/PasswordPairing.cpp
        src/Security/PairingManager.cpp
        src/Security/PairingStore.cpp
        src/Security/PairingRecord.cpp
        src/Network/HandshakeExtension.cpp
        src/App/Log.cpp
    )
    target_link_libraries(SecureChannelTests PRIVATE bcrypt crypt32)
    add_executable(PointerTests
        tests/PointerTests.cpp
        src/Input/Pointer.cpp
        src/Input/PointerCursor.cpp
    )
    target_link_libraries(PointerTests PRIVATE user32 gdi32)
    add_executable(DisplayTests
        tests/DisplayTests.cpp
        src/App/Dpi.cpp
        src/Decoder/H264Sps.cpp
    )
    target_link_libraries(DisplayTests PRIVATE user32 gdi32 d3dcompiler)
    add_executable(NetworkTests
        tests/NetworkTests.cpp
        src/Network/FrameAssembler.cpp
        src/Network/DelayMonitor.cpp
    )
    add_executable(DiscoveryTests
        tests/DiscoveryTests.cpp
        src/Discovery/MdnsMessage.cpp
        src/Discovery/ServiceTable.cpp
        src/Discovery/TailscaleStatus.cpp
        src/App/MacAddress.cpp
        src/Network/HandshakeExtension.cpp
    )
    add_executable(IdentityTests
        tests/IdentityTests.cpp
        src/Network/HandshakeExtension.cpp
        src/App/Settings.cpp
        src/Security/PairingRecord.cpp
    )
    add_executable(PairingTests
        tests/PairingTests.cpp
        src/Security/PairingStore.cpp
        src/Security/PairingPolicy.cpp
        src/Security/PairingRecord.cpp
        src/Network/HandshakeExtension.cpp
    )
    add_executable(SystemTests
        tests/SystemTests.cpp
        src/App/SingleInstance.cpp
        src/Network/UdpPort.cpp
    )
    target_link_libraries(SystemTests PRIVATE ws2_32 iphlpapi user32)
    add_executable(SecurityTests
        tests/SecurityTests.cpp
        src/App/Log.cpp
        src/App/SecurityLog.cpp
        src/Security/Crypto.cpp
        src/Security/SecureChannel.cpp
        src/Network/HandshakeExtension.cpp
        src/Discovery/MdnsMessage.cpp
        src/Discovery/ServiceTable.cpp
    )
    target_link_libraries(SecurityTests PRIVATE bcrypt crypt32)
    foreach(test PipelineMetricsTests AppLogicTests SecureChannelTests PointerTests DisplayTests NetworkTests
                 DiscoveryTests IdentityTests PairingTests SystemTests SecurityTests)
        target_include_directories(${test} PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)
        target_compile_definitions(${test} PRIVATE UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)
        if(MSVC)
            target_compile_options(${test} PRIVATE /W4 /permissive- /utf-8)
        endif()
        add_test(NAME ${test} COMMAND ${test})
    endforeach()
endif()
