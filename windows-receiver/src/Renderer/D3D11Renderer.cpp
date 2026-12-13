// =============================================================================
// D3D11Renderer.cpp — Direct3D 11 rendering pipeline implementation
// =============================================================================

#include "Renderer/D3D11Renderer.h"
#include "App/Log.h"
#include "Renderer/TestPatternShader.h"
#include "Performance/PipelineClock.h"
#include "App/Utf8.h"
#include "Input/VideoViewport.h"
#include "Renderer/VideoShaders.h"

#include <initializer_list>
#include <d3dcompiler.h>
#include <d3d10.h>     // ID3D10Multithread (required by Media Foundation on a shared device)
#include <dxgi1_2.h>
#include <dxgi1_3.h>
#include <dxgi1_5.h>
#include <dxgi1_6.h>
#include <algorithm>
#include <stdexcept>
#include <string>
#include <cstdio>
#include <vector>

#pragma comment(lib, "d3d11.lib")
#pragma comment(lib, "dxgi.lib")
#pragma comment(lib, "d3dcompiler.lib")
#pragma comment(lib, "d2d1.lib")
#pragma comment(lib, "dwrite.lib")

// Helper: throw on HRESULT failure with descriptive message
static void ThrowIfFailed(HRESULT hr, const char* operation) {
    if (FAILED(hr)) {
        char msg[256];
        snprintf(msg, sizeof(msg), "%s failed (HRESULT: 0x%08lX)", operation, hr);
        throw std::runtime_error(msg);
    }
}

// =============================================================================
// Construction
// =============================================================================

D3D11Renderer::D3D11Renderer(HWND hwnd, int width, int height, GpuPreference gpuPreference,
                             RendererMode mode)
    : hwnd_(hwnd), mode_(mode), width_(width), height_(height)
{
    CreateDeviceAndSwapChain(hwnd, width, height, gpuPreference);
    CreateRenderTarget();
    CompileShaders();
    CreateConstantBuffer();

    // The diagnostics overlay is optional: a Direct2D/DirectWrite failure must
    // not take the display down with it
    try {
        CreateD2DResources();
        overlayAvailable_ = true;
    } catch (const std::exception& e) {
        LOG_WARN("Renderer") << "Diagnostics overlay unavailable: " << e.what();
        d2dContext_.Reset();
    }
    CreateNV12Resources();
    CreatePointerResources();
}

D3D11Renderer::~D3D11Renderer() {
    if (frameLatencyWaitable_) CloseHandle(frameLatencyWaitable_);
}

// =============================================================================
// Device & Swap Chain
// =============================================================================

void D3D11Renderer::LogAdapters() {
    ComPtr<IDXGIFactory1> factory;
    if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) return;

    ComPtr<IDXGIAdapter1> adapter;
    for (UINT i = 0; factory->EnumAdapters1(i, &adapter) != DXGI_ERROR_NOT_FOUND; i++) {
        DXGI_ADAPTER_DESC1 desc;
        adapter->GetDesc1(&desc);
        if (!(desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE)) {
            LOGF_INFO("Renderer", "GPU %u: %s (%llu MB VRAM, vendor 0x%04X)%s", i,
                      WideToUtf8(desc.Description).c_str(),
                      (unsigned long long)(desc.DedicatedVideoMemory / (1024 * 1024)),
                      desc.VendorId, i == 0 ? "  <- Windows default" : "");
        }
        adapter.Reset();
    }
}

void D3D11Renderer::CheckDeviceLost(HRESULT hr, const char* operation) {
    if (hr != DXGI_ERROR_DEVICE_REMOVED && hr != DXGI_ERROR_DEVICE_RESET) return;
    if (!deviceLost_) {
        HRESULT reason = device_ ? device_->GetDeviceRemovedReason() : hr;
        LOGF_ERROR("Renderer", "GPU device lost during %s (0x%08lX, reason 0x%08lX)",
               operation, (unsigned long)hr, (unsigned long)reason);
    }
    deviceLost_ = true;
}

void D3D11Renderer::CreateDeviceAndSwapChain(HWND hwnd, int width, int height,
                                              GpuPreference pref) {
    // 0. Pick the adapter. Default (nullptr) = Windows' choice, which on hybrid
    //    laptops is the integrated GPU that drives the built-in panel.
    ComPtr<IDXGIAdapter1> chosenAdapter;
    if (pref != GpuPreference::Default && mode_ != RendererMode::Software) {
        ComPtr<IDXGIFactory6> factory6;
        if (SUCCEEDED(CreateDXGIFactory1(IID_PPV_ARGS(&factory6)))) {
            factory6->EnumAdapterByGpuPreference(
                0,
                pref == GpuPreference::HighPerformance
                    ? DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE
                    : DXGI_GPU_PREFERENCE_MINIMUM_POWER,
                IID_PPV_ARGS(&chosenAdapter));
        }
        if (!chosenAdapter) {
            LOGF_WARN("Renderer", "GPU preference needs Windows 10 1803+ — using default adapter");
        }
    }

    // 1. Create D3D11 device with BGRA support (needed for D2D interop) and
    //    video support (the hardware H.264 decoder shares this device)
    UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
    if (mode_ == RendererMode::Full) flags |= D3D11_CREATE_DEVICE_VIDEO_SUPPORT;
#ifdef _DEBUG
    flags |= D3D11_CREATE_DEVICE_DEBUG;
#endif

    // 11_1 is refused outright (E_INVALIDARG) by runtimes that predate it, so
    // the compatible path starts at 11_0. Shaders are compiled for whatever level we get.
    D3D_FEATURE_LEVEL fullLevels[] = {
        D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0,
    };
    D3D_FEATURE_LEVEL compatibleLevels[] = {
        D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0,
    };
    const bool full = mode_ == RendererMode::Full;
    D3D_DRIVER_TYPE driverType = mode_ == RendererMode::Software ? D3D_DRIVER_TYPE_WARP
                               : chosenAdapter ? D3D_DRIVER_TYPE_UNKNOWN : D3D_DRIVER_TYPE_HARDWARE;

    auto createDevice = [&](UINT createFlags) {
        D3D_FEATURE_LEVEL featureLevel;
        return D3D11CreateDevice(
            mode_ == RendererMode::Software ? nullptr : chosenAdapter.Get(),
            driverType,
            nullptr,
            createFlags,
            full ? fullLevels : compatibleLevels,
            full ? (UINT)_countof(fullLevels) : (UINT)_countof(compatibleLevels),
            D3D11_SDK_VERSION,
            &device_,
            &featureLevel,
            &context_
        );
    };
    HRESULT hr = createDevice(flags);
    // A Debug build asks for the debug layer, which only PCs with Windows'
    // optional "Graphics Tools" have; without it every device fails with this
    if (hr == DXGI_ERROR_SDK_COMPONENT_MISSING && (flags & D3D11_CREATE_DEVICE_DEBUG)) {
        LOGF_WARN("Renderer", "Direct3D debug layer not installed (optional feature \"Graphics Tools\") "
                  "— continuing without it. Build Release for normal use.");
        flags &= ~D3D11_CREATE_DEVICE_DEBUG;
        hr = createDevice(flags);
    }
    bool videoDevice = SUCCEEDED(hr) && full;
    if (FAILED(hr) && full) {
        LOGF_WARN("Renderer", "No video support on this adapter (0x%08lX) — software decoding",
               (unsigned long)hr);
        hr = createDevice(flags & ~D3D11_CREATE_DEVICE_VIDEO_SUPPORT);
    }
    ThrowIfFailed(hr, "D3D11CreateDevice");
    LOGF_INFO("Renderer", "Device: feature level %X.%X, %s mode",
              (device_->GetFeatureLevel() >> 12) & 0xF, (device_->GetFeatureLevel() >> 8) & 0xF,
              RendererModeName(mode_));

    // Hardware decode writes NV12 textures that we sample as R8 (Y) + R8G8 (UV)
    UINT nv12Support = 0;
    bool nv12Sampling = SUCCEEDED(device_->CheckFormatSupport(DXGI_FORMAT_NV12, &nv12Support)) &&
                        (nv12Support & D3D11_FORMAT_SUPPORT_TEXTURE2D) &&
                        (nv12Support & D3D11_FORMAT_SUPPORT_SHADER_SAMPLE);
    ComPtr<ID3D10Multithread> multithread;
    if (videoDevice && nv12Sampling && SUCCEEDED(device_.As(&multithread))) {
        multithread->SetMultithreadProtected(TRUE);   // MF may touch the device internally
        supportsHardwareVideo_ = true;
    } else if (videoDevice) {
        LOGF_WARN("Renderer", "GPU cannot sample NV12 textures — software decoding");
    }

    // 2. Get DXGI factory from the device
    ComPtr<IDXGIDevice> dxgiDevice;
    hr = device_.As(&dxgiDevice);
    ThrowIfFailed(hr, "Query IDXGIDevice");

    ComPtr<IDXGIAdapter> adapter;
    hr = dxgiDevice->GetAdapter(&adapter);
    ThrowIfFailed(hr, "GetAdapter");

    // Store adapter name for display
    DXGI_ADAPTER_DESC adapterDesc;
    adapter->GetDesc(&adapterDesc);
    adapterName_ = adapterDesc.Description;

    ComPtr<IDXGIFactory2> factory;
    hr = adapter->GetParent(IID_PPV_ARGS(&factory));
    ThrowIfFailed(hr, "Get IDXGIFactory2");

    // 3. Create swap chain. Tearing (present without waiting for the refresh)
    //    needs DXGI 1.5 and driver support.
    ComPtr<IDXGIFactory5> factory5;
    BOOL tearing = FALSE;
    if (FAILED(factory.As(&factory5)) ||
        FAILED(factory5->CheckFeatureSupport(DXGI_FEATURE_PRESENT_ALLOW_TEARING, &tearing, sizeof(tearing)))) {
        tearing = FALSE;
    }
    CreateSwapChain(factory.Get(), hwnd, width, height, tearing == TRUE);

    // By default DXGI queues up to 3 frames: measured as ~3 refreshes (45-50 ms)
    // between Present() and scan-out. One frame in flight is enough.
    ComPtr<IDXGISwapChain2> swapChain2;
    if ((swapChainFlags_ & DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT) &&
        SUCCEEDED(swapChain_.As(&swapChain2)) &&
        SUCCEEDED(swapChain2->SetMaximumFrameLatency(1))) {
        frameLatencyWaitable_ = swapChain2->GetFrameLatencyWaitableObject();
    } else {
        ComPtr<IDXGIDevice1> dxgiDevice1;
        if (SUCCEEDED(device_.As(&dxgiDevice1))) dxgiDevice1->SetMaximumFrameLatency(1);
    }
    LOGF_INFO("Renderer", "Frame latency: 1 frame (%s), hardware video: %s",
           frameLatencyWaitable_ ? "waitable swap chain" : "device limit",
           supportsHardwareVideo_ ? "yes" : "no");

    // Disable Alt+Enter fullscreen toggle (we handle it ourselves)
    factory->MakeWindowAssociation(hwnd, DXGI_MWA_NO_ALT_ENTER);
}

void D3D11Renderer::CreateSwapChain(IDXGIFactory2* factory, HWND hwnd, int width, int height,
                                    bool tearingSupported) {
    // Newest first (SwapChainPlan in RendererTypes.h): the waitable object
    // (Phase 17: render only when the frame goes straight out), tearing
    // (step 3: present without waiting), then plainer chains
    HRESULT hr = E_FAIL;
    for (const SwapChainAttempt& a : SwapChainPlan(mode_, tearingSupported)) {
        const DXGI_SWAP_EFFECT effect = a.effect == SwapEffect::FlipDiscard ? DXGI_SWAP_EFFECT_FLIP_DISCARD
                                      : a.effect == SwapEffect::FlipSequential ? DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL
                                      : DXGI_SWAP_EFFECT_DISCARD;
        const UINT flags = (a.waitable ? DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT : 0) |
                           (a.tearing ? DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING : 0);
        DXGI_SWAP_CHAIN_DESC1 scd = {};
        scd.Width       = static_cast<UINT>(width);
        scd.Height      = static_cast<UINT>(height);
        scd.Format      = DXGI_FORMAT_B8G8R8A8_UNORM;
        scd.SampleDesc  = { 1, 0 };
        scd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
        scd.BufferCount = 2;
        scd.SwapEffect  = effect;
        scd.AlphaMode   = DXGI_ALPHA_MODE_IGNORE;
        scd.Flags       = flags;

        hr = factory->CreateSwapChainForHwnd(device_.Get(), hwnd, &scd, nullptr, nullptr, &swapChain_);
        if (SUCCEEDED(hr)) {
            swapChainFlags_ = flags;
            tearingAllowed_ = a.tearing;
            LOGF_INFO("Renderer", "Swap chain: %s", a.name);
            return;
        }
        LOGF_WARN("Renderer", "Swap chain (%s) refused: 0x%08lX", a.name, (unsigned long)hr);
    }
    ThrowIfFailed(hr, "CreateSwapChainForHwnd");
}

std::string D3D11Renderer::ShaderProfile(const char* stage) const {
    // Shader Model 5 needs feature level 11; 10.x devices take SM 4.x bytecode
    D3D_FEATURE_LEVEL level = device_->GetFeatureLevel();
    const char* model = level >= D3D_FEATURE_LEVEL_11_0 ? "5_0"
                      : level >= D3D_FEATURE_LEVEL_10_1 ? "4_1" : "4_0";
    return std::string(stage) + "_" + model;
}

// =============================================================================
// Render Target
// =============================================================================

void D3D11Renderer::CreateRenderTarget() {
    ComPtr<ID3D11Texture2D> backBuffer;
    HRESULT hr = swapChain_->GetBuffer(0, IID_PPV_ARGS(&backBuffer));
    ThrowIfFailed(hr, "GetBuffer(0)");

    hr = device_->CreateRenderTargetView(backBuffer.Get(), nullptr, &rtv_);
    ThrowIfFailed(hr, "CreateRenderTargetView");
}

void D3D11Renderer::ReleaseRenderTarget() {
    context_->OMSetRenderTargets(0, nullptr, nullptr);
    context_->Flush();
    rtv_.Reset();
}

// =============================================================================
// Shader Compilation
// =============================================================================

void D3D11Renderer::CompileShaders() {
    const char* source = Shaders::kTestPatternHLSL;
    UINT compileFlags = D3DCOMPILE_OPTIMIZATION_LEVEL3;
#ifdef _DEBUG
    compileFlags = D3DCOMPILE_DEBUG | D3DCOMPILE_SKIP_OPTIMIZATION;
#endif

    // Compile vertex shader
    ComPtr<ID3DBlob> vsBlob, errorBlob;
    HRESULT hr = D3DCompile(
        source, strlen(source),
        "TestPattern.hlsl",
        nullptr, nullptr,
        "VSMain", ShaderProfile("vs").c_str(),
        compileFlags, 0,
        &vsBlob, &errorBlob
    );
    if (FAILED(hr)) {
        std::string errorMsg = "Vertex shader compilation failed";
        if (errorBlob) {
            errorMsg += ": ";
            errorMsg += static_cast<const char*>(errorBlob->GetBufferPointer());
        }
        throw std::runtime_error(errorMsg);
    }

    hr = device_->CreateVertexShader(
        vsBlob->GetBufferPointer(), vsBlob->GetBufferSize(),
        nullptr, &vertexShader_
    );
    ThrowIfFailed(hr, "CreateVertexShader");

    // Compile pixel shader
    ComPtr<ID3DBlob> psBlob;
    errorBlob.Reset();
    hr = D3DCompile(
        source, strlen(source),
        "TestPattern.hlsl",
        nullptr, nullptr,
        "PSMain", ShaderProfile("ps").c_str(),
        compileFlags, 0,
        &psBlob, &errorBlob
    );
    if (FAILED(hr)) {
        std::string errorMsg = "Pixel shader compilation failed";
        if (errorBlob) {
            errorMsg += ": ";
            errorMsg += static_cast<const char*>(errorBlob->GetBufferPointer());
        }
        throw std::runtime_error(errorMsg);
    }

    hr = device_->CreatePixelShader(
        psBlob->GetBufferPointer(), psBlob->GetBufferSize(),
        nullptr, &pixelShader_
    );
    ThrowIfFailed(hr, "CreatePixelShader");
}

// =============================================================================
// Constant Buffer
// =============================================================================

void D3D11Renderer::CreateConstantBuffer() {
    D3D11_BUFFER_DESC cbd = {};
    cbd.ByteWidth      = sizeof(ShaderConstants);
    cbd.Usage           = D3D11_USAGE_DYNAMIC;
    cbd.BindFlags       = D3D11_BIND_CONSTANT_BUFFER;
    cbd.CPUAccessFlags  = D3D11_CPU_ACCESS_WRITE;

    HRESULT hr = device_->CreateBuffer(&cbd, nullptr, &constantBuffer_);
    ThrowIfFailed(hr, "CreateBuffer (constants)");
}

// =============================================================================
// D2D1 / DirectWrite Resources for Stats Overlay
// =============================================================================

void D3D11Renderer::CreateD2DResources() {
    HRESULT hr;

    // Create D2D1 factory
    hr = D2D1CreateFactory(
        D2D1_FACTORY_TYPE_SINGLE_THREADED,
        IID_PPV_ARGS(&d2dFactory_)
    );
    ThrowIfFailed(hr, "D2D1CreateFactory");

    // Create D2D1 device from DXGI device
    ComPtr<IDXGIDevice> dxgiDevice;
    device_.As(&dxgiDevice);

    hr = d2dFactory_->CreateDevice(dxgiDevice.Get(), &d2dDevice_);
    ThrowIfFailed(hr, "D2D1 CreateDevice");

    // Create D2D1 device context
    hr = d2dDevice_->CreateDeviceContext(
        D2D1_DEVICE_CONTEXT_OPTIONS_NONE, &d2dContext_
    );
    ThrowIfFailed(hr, "D2D1 CreateDeviceContext");

    // Create DirectWrite factory
    hr = DWriteCreateFactory(
        DWRITE_FACTORY_TYPE_SHARED,
        __uuidof(IDWriteFactory),
        reinterpret_cast<IUnknown**>(dwriteFactory_.GetAddressOf())
    );
    ThrowIfFailed(hr, "DWriteCreateFactory");

    // Create text formats
    hr = dwriteFactory_->CreateTextFormat(
        L"Consolas",           // monospace for stats
        nullptr,
        DWRITE_FONT_WEIGHT_NORMAL,
        DWRITE_FONT_STYLE_NORMAL,
        DWRITE_FONT_STRETCH_NORMAL,
        14.0f,
        L"en-us",
        &statsTextFormat_
    );
    ThrowIfFailed(hr, "CreateTextFormat (stats)");

    // Windows 11's own text faces when they are there (Windows 10: Segoe UI)
    ComPtr<IDWriteFontCollection> fonts;
    dwriteFactory_->GetSystemFontCollection(&fonts);
    auto pick = [&fonts](std::initializer_list<const wchar_t*> families) -> const wchar_t* {
        for (const wchar_t* family : families) {
            UINT32 index = 0;
            BOOL exists = FALSE;
            if (fonts && SUCCEEDED(fonts->FindFamilyName(family, &index, &exists)) && exists) return family;
        }
        return L"Segoe UI";
    };
    const wchar_t* face = pick({ L"Segoe UI Variable Text", L"Segoe UI Variable" });
    const wchar_t* titleFace = pick({ L"Segoe UI Variable Display", L"Segoe UI Variable" });
    hr = dwriteFactory_->CreateTextFormat(
        face,
        nullptr,
        DWRITE_FONT_WEIGHT_SEMI_BOLD,
        DWRITE_FONT_STYLE_NORMAL,
        DWRITE_FONT_STRETCH_NORMAL,
        13.0f,
        L"en-us",
        &titleTextFormat_
    );
    ThrowIfFailed(hr, "CreateTextFormat (title)");

    // Status card: centered title, body and key hints
    auto centered = [this](const wchar_t* family, float size, DWRITE_FONT_WEIGHT weight,
                           ComPtr<IDWriteTextFormat>& out, const char* what) {
        HRESULT r = dwriteFactory_->CreateTextFormat(family, nullptr, weight,
            DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, L"en-us", &out);
        ThrowIfFailed(r, what);
        out->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
        out->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_NEAR);
    };
    centered(titleFace, 26.0f, DWRITE_FONT_WEIGHT_SEMI_BOLD, statusTitleFormat_, "CreateTextFormat (status title)");
    centered(face, 16.0f, DWRITE_FONT_WEIGHT_NORMAL, statusBodyFormat_, "CreateTextFormat (status body)");
    centered(face, 13.0f, DWRITE_FONT_WEIGHT_NORMAL, statusFooterFormat_, "CreateTextFormat (status footer)");
    centered(face, 15.0f, DWRITE_FONT_WEIGHT_NORMAL, noticeFormat_, "CreateTextFormat (notice)");

    // The list of Macs (DEVICES.md D1): one line per row, centred in its
    // height; a name too long for the row ends in "…"
    auto rowFormat = [this, face](float size, DWRITE_FONT_WEIGHT weight, DWRITE_TEXT_ALIGNMENT alignment,
                                  ComPtr<IDWriteTextFormat>& out, const char* what) {
        HRESULT r = dwriteFactory_->CreateTextFormat(face, nullptr, weight,
            DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, L"en-us", &out);
        ThrowIfFailed(r, what);
        out->SetTextAlignment(alignment);
        out->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        out->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
    };
    rowFormat(16.0f, DWRITE_FONT_WEIGHT_NORMAL, DWRITE_TEXT_ALIGNMENT_LEADING, statusRowFormat_,
              "CreateTextFormat (list name)");
    rowFormat(13.0f, DWRITE_FONT_WEIGHT_NORMAL, DWRITE_TEXT_ALIGNMENT_TRAILING, statusRowDetailFormat_,
              "CreateTextFormat (list detail)");
    rowFormat(13.0f, DWRITE_FONT_WEIGHT_NORMAL, DWRITE_TEXT_ALIGNMENT_CENTER, statusRowKeyFormat_,
              "CreateTextFormat (list number)");
    rowFormat(13.0f, DWRITE_FONT_WEIGHT_NORMAL, DWRITE_TEXT_ALIGNMENT_LEADING, statusRowBelowFormat_,
              "CreateTextFormat (list line under a name)");
    // Windows' own icons, when its icon font is there (Windows 11: Fluent, 10: MDL2)
    for (const wchar_t* family : { L"Segoe Fluent Icons", L"Segoe MDL2 Assets" }) {
        UINT32 index = 0;
        BOOL exists = FALSE;
        if (!fonts || FAILED(fonts->FindFamilyName(family, &index, &exists)) || !exists) continue;
        for (auto [size, format] : { std::pair<float, ComPtr<IDWriteTextFormat>*>{ 22.0f, &iconFormat_ },
                                     std::pair<float, ComPtr<IDWriteTextFormat>*>{ 11.0f, &smallIconFormat_ } }) {
            if (SUCCEEDED(dwriteFactory_->CreateTextFormat(family, nullptr, DWRITE_FONT_WEIGHT_NORMAL,
                    DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, L"en-us", format->GetAddressOf()))) {
                (*format)->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
                (*format)->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
            }
        }
        break;
    }
    if (SUCCEEDED(dwriteFactory_->CreateEllipsisTrimmingSign(statusRowFormat_.Get(), &statusRowEllipsis_))) {
        const DWRITE_TRIMMING trimming{ DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0 };
        statusRowFormat_->SetTrimming(&trimming, statusRowEllipsis_.Get());
        statusRowBelowFormat_->SetTrimming(&trimming, statusRowEllipsis_.Get());
    }
}

// =============================================================================
// Resize
// =============================================================================

void D3D11Renderer::Resize(int width, int height) {
    if (width <= 0 || height <= 0) return;
    if (width == width_ && height == height_) return;

    width_  = width;
    height_ = height;

    // Release D2D target (it holds a ref to the back buffer)
    if (d2dContext_) {
        d2dContext_->SetTarget(nullptr);
    }
    textBrush_.Reset();
    bgBrush_.Reset();
    accentBrush_.Reset();

    // Release D3D11 render target
    ReleaseRenderTarget();

    // Resize swap chain buffers. Failure must not kill the app: flag the
    // device as lost and let the owner rebuild the renderer.
    HRESULT hr = swapChain_->ResizeBuffers(
        0, static_cast<UINT>(width), static_cast<UINT>(height),
        DXGI_FORMAT_UNKNOWN, swapChainFlags_   // flags must match creation
    );
    if (FAILED(hr)) {
        LOGF_ERROR("Renderer", "ResizeBuffers failed (0x%08lX) — recreating renderer",
               (unsigned long)hr);
        deviceLost_ = true;
        return;
    }

    // Recreate render target
    try {
        CreateRenderTarget();
    } catch (const std::exception& e) {
        LOGF_ERROR("Renderer", "%s — recreating renderer", e.what());
        deviceLost_ = true;
    }
}

// =============================================================================
// Render
// =============================================================================

void D3D11Renderer::Render(float time, float frameCount, const std::wstring* overlayText,
                           const StatusCard* status, const PointerSprite* pointer, const std::wstring* notice) {
    if (deviceLost_ || !rtv_) return;  // owner recreates the renderer

    // ── 1. Update constant buffer ───────────────────────────────────────────
    D3D11_MAPPED_SUBRESOURCE mapped;
    HRESULT hr = context_->Map(constantBuffer_.Get(), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped);
    if (SUCCEEDED(hr)) {
        auto* cb = static_cast<ShaderConstants*>(mapped.pData);
        cb->time        = time;
        cb->resolutionX = static_cast<float>(width_);
        cb->resolutionY = static_cast<float>(height_);
        cb->frameCount  = frameCount;
        context_->Unmap(constantBuffer_.Get(), 0);
    }

    // ── 2. Set up pipeline ──────────────────────────────────────────────────
    context_->OMSetRenderTargets(1, rtv_.GetAddressOf(), nullptr);

    // Black for letterbox/pillarbox bars; a calm dark background behind a
    // status card when there is no picture yet
    const bool showVideo = hasVideoFrame_ && frameYSRV_ && frameUVSRV_;
    float black[] = { 0.0f, 0.0f, 0.0f, 1.0f };
    float slate[] = { 0.055f, 0.063f, 0.082f, 1.0f };
    context_->ClearRenderTargetView(rtv_.Get(), (!showVideo && status) ? slate : black);

    D3D11_VIEWPORT viewport = {};
    viewport.MaxDepth = 1.0f;

    // ── 3. Draw fullscreen triangle ─────────────────────────────────────────
    context_->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    context_->IASetInputLayout(nullptr);
    if (showVideo) {
        // Letterbox / pillarbox to keep the video's aspect ratio (the mouse
        // mapping in InputCapture uses the same rectangle)
        VideoViewport fit = ComputeVideoViewport((float)width_, (float)height_,
                                                 (float)nv12Width_, (float)nv12Height_);
        viewport.TopLeftX = fit.x;
        viewport.TopLeftY = fit.y;
        viewport.Width    = fit.width;
        viewport.Height   = fit.height;
        context_->RSSetViewports(1, &viewport);

        // R12: 1:1 when the Mac sent this screen's pixels, else scaled with
        // the bicubic shader. Logged when it changes (receiver.log).
        const bool oneToOne = IsOneToOne(fit, (float)nv12Width_, (float)nv12Height_);
        if (oneToOne != videoOneToOne_ || fit.width != videoShownW_) {
            LOGF_INFO("Renderer", "Picture %ux%u shown %s at %.0fx%.0f in a %dx%d window", nv12Width_, nv12Height_,
                      oneToOne ? "1:1" : "scaled (bicubic)", fit.width, fit.height, width_, height_);
            videoOneToOne_ = oneToOne;
            videoShownW_ = fit.width;
        }
        ID3D11PixelShader* shader = !oneToOne && nv12ScaledPixelShader_ ? nv12ScaledPixelShader_.Get()
                                                                         : nv12PixelShader_.Get();

        // Colour from brightness (1.1.3): the lines first, at the colour's resolution
        const bool fromBrightness = EnsureFitTextures(nv12Width_ / 2, nv12Height_ / 2);
        if (fromBrightness) {
            FitColourLines();
            context_->RSSetViewports(1, &viewport);
            shader = !oneToOne ? nv12ScaledFromBrightnessPixelShader_.Get() : nv12FromBrightnessPixelShader_.Get();
        }

        // Render NV12 video frame via GPU YUV→RGB shader
        context_->VSSetShader(vertexShader_.Get(), nullptr, 0);
        context_->PSSetShader(shader, nullptr, 0);
        context_->PSSetConstantBuffers(1, 1, videoConstants_.GetAddressOf());
        ID3D11ShaderResourceView* srvs[4] = { frameYSRV_.Get(), frameUVSRV_.Get(), fitLineSRV_.Get(), fitHowSRV_.Get() };
        context_->PSSetShaderResources(0, fromBrightness ? 4 : 2, srvs);
        context_->PSSetSamplers(0, 1, videoSampler_.GetAddressOf());
        context_->Draw(3, 0);

        // Unbind SRVs (the line targets are drawn into again next frame)
        ID3D11ShaderResourceView* nullSRVs[4] = { nullptr, nullptr, nullptr, nullptr };
        context_->PSSetShaderResources(0, fromBrightness ? 4 : 2, nullSRVs);
    } else if (!status) {
        // Render test pattern (full window)
        viewport.Width  = (float)width_;
        viewport.Height = (float)height_;
        context_->RSSetViewports(1, &viewport);

        context_->VSSetShader(vertexShader_.Get(), nullptr, 0);
        context_->PSSetShader(pixelShader_.Get(), nullptr, 0);
        context_->PSSetConstantBuffers(0, 1, constantBuffer_.GetAddressOf());
        context_->Draw(3, 0);
    }

    // ── 4. Direct2D: status card and diagnostics overlay ───────────────────
    statusRowRects_.clear();   // DrawStatusCard records the rows it draws
    const bool wantOverlay = overlayText && !overlayText->empty();
    const bool wantNotice = notice && !notice->empty();
    if ((wantOverlay || wantNotice || status) && d2dContext_) {
        ComPtr<IDXGISurface> surface;
        hr = swapChain_->GetBuffer(0, IID_PPV_ARGS(&surface));
        ComPtr<ID2D1Bitmap1> d2dTarget;
        if (SUCCEEDED(hr)) {
            D2D1_BITMAP_PROPERTIES1 bitmapProps = {};
            bitmapProps.pixelFormat.format    = DXGI_FORMAT_B8G8R8A8_UNORM;
            bitmapProps.pixelFormat.alphaMode = D2D1_ALPHA_MODE_PREMULTIPLIED;
            bitmapProps.bitmapOptions         = D2D1_BITMAP_OPTIONS_TARGET
                                              | D2D1_BITMAP_OPTIONS_CANNOT_DRAW;
            bitmapProps.dpiX = 96.0f;
            bitmapProps.dpiY = 96.0f;
            hr = d2dContext_->CreateBitmapFromDxgiSurface(surface.Get(), &bitmapProps, &d2dTarget);
        }
        if (SUCCEEDED(hr)) {
            d2dContext_->SetTarget(d2dTarget.Get());
            d2dContext_->BeginDraw();
            // Laid out at 100 %, drawn at the screen's scale (sharp: text is vector)
            d2dContext_->SetTransform(D2D1::Matrix3x2F::Scale(uiScale_, uiScale_));
            if (status) DrawStatusCard(*status, showVideo);
            if (wantOverlay) DrawOverlay(*overlayText);
            if (wantNotice) DrawNotice(*notice);
            d2dContext_->SetTransform(D2D1::Matrix3x2F::Identity());
            d2dContext_->EndDraw();
            d2dContext_->SetTarget(nullptr);
        }
    }

    // ── 5. The Mac's pointer, on top of everything ──────────────────────────
    if (pointer) DrawPointer(*pointer);

    // ── 6. Present: on the next refresh, or at once (step 3, may tear) ──────
    const PresentParams present = ChoosePresent(presentImmediately_, tearingAllowed_);
    hr = swapChain_->Present(present.syncInterval, present.allowTearing ? DXGI_PRESENT_ALLOW_TEARING : 0);
    CheckDeviceLost(hr, "Present");
}

void D3D11Renderer::ClearVideoFrame() {
    hasVideoFrame_ = false;
    frameYSRV_.Reset();
    frameUVSRV_.Reset();
}

int D3D11Renderer::StatusRowAt(int x, int y) const {
    const float fx = static_cast<float>(x), fy = static_cast<float>(y);
    for (size_t i = 0; i < statusRowRects_.size(); i++) {
        const D2D1_RECT_F& r = statusRowRects_[i];
        if (fx >= r.left && fx < r.right && fy >= r.top && fy < r.bottom) return static_cast<int>(i);
    }
    return -1;
}

bool D3D11Renderer::SetUiScale(float scale) {
    scale = (std::min)((std::max)(scale, 1.0f), 4.0f);
    if (scale == uiScale_) return false;
    uiScale_ = scale;
    return true;
}

// =============================================================================
// Pointer (docs/SMOOTHNESS.md, step 1)
// =============================================================================

void D3D11Renderer::CreatePointerResources() {
    // Optional like the overlay: without it the Mac keeps the pointer in the video
    const char* pointerPS = R"(
        Texture2D    pointerTex : register(t0);
        SamplerState samp       : register(s0);

        struct PSInput {
            float4 pos : SV_Position;
            float2 uv  : TEXCOORD0;
        };

        float4 main(PSInput input) : SV_Target {
            return pointerTex.Sample(samp, input.uv);   // premultiplied
        }
    )";
    ComPtr<ID3DBlob> psBlob, errBlob;
    HRESULT hr = D3DCompile(pointerPS, strlen(pointerPS), "pointerPS",
        nullptr, nullptr, "main", ShaderProfile("ps").c_str(), 0, 0, &psBlob, &errBlob);
    if (FAILED(hr)) {
        LOGF_WARN("Renderer", "Pointer shader compilation failed: %s — pointer stays in the video",
                  errBlob ? static_cast<const char*>(errBlob->GetBufferPointer()) : "(no message)");
        return;
    }

    // out = pointer + (1 - pointer alpha) × picture
    D3D11_BLEND_DESC blend = {};
    blend.RenderTarget[0].BlendEnable           = TRUE;
    blend.RenderTarget[0].SrcBlend              = D3D11_BLEND_ONE;
    blend.RenderTarget[0].DestBlend             = D3D11_BLEND_INV_SRC_ALPHA;
    blend.RenderTarget[0].BlendOp               = D3D11_BLEND_OP_ADD;
    blend.RenderTarget[0].SrcBlendAlpha         = D3D11_BLEND_ONE;
    blend.RenderTarget[0].DestBlendAlpha        = D3D11_BLEND_INV_SRC_ALPHA;
    blend.RenderTarget[0].BlendOpAlpha          = D3D11_BLEND_OP_ADD;
    blend.RenderTarget[0].RenderTargetWriteMask = D3D11_COLOR_WRITE_ENABLE_ALL;

    D3D11_SAMPLER_DESC sampler = {};
    sampler.Filter   = D3D11_FILTER_MIN_MAG_MIP_POINT;
    sampler.AddressU = D3D11_TEXTURE_ADDRESS_CLAMP;
    sampler.AddressV = D3D11_TEXTURE_ADDRESS_CLAMP;
    sampler.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;

    ComPtr<ID3D11PixelShader> shader;
    if (FAILED(hr = device_->CreatePixelShader(psBlob->GetBufferPointer(), psBlob->GetBufferSize(),
                                               nullptr, &shader)) ||
        FAILED(hr = device_->CreateBlendState(&blend, &pointerBlend_)) ||
        FAILED(hr = device_->CreateSamplerState(&sampler, &pointerSampler_))) {
        LOGF_WARN("Renderer", "Pointer resources failed (0x%08lX) — pointer stays in the video",
                  (unsigned long)hr);
        return;
    }
    pointerPixelShader_ = shader;
}

void D3D11Renderer::SetPointerImage(const uint8_t* bgra, int width, int height) {
    pointerSRV_.Reset();
    pointerWidth_ = pointerHeight_ = 0;
    if (!bgra || width < 1 || height < 1 || deviceLost_ || !pointerPixelShader_) return;

    // RGBA is sampleable on every feature level
    std::vector<uint8_t> rgba(bgra, bgra + static_cast<size_t>(width) * height * 4);
    for (size_t i = 0; i < rgba.size(); i += 4) std::swap(rgba[i], rgba[i + 2]);

    D3D11_TEXTURE2D_DESC desc = {};
    desc.Width = static_cast<UINT>(width);
    desc.Height = static_cast<UINT>(height);
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_IMMUTABLE;
    desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    D3D11_SUBRESOURCE_DATA init = { rgba.data(), static_cast<UINT>(width * 4), 0 };

    ComPtr<ID3D11Texture2D> texture;
    HRESULT hr = device_->CreateTexture2D(&desc, &init, &texture);
    if (SUCCEEDED(hr)) hr = device_->CreateShaderResourceView(texture.Get(), nullptr, &pointerSRV_);
    if (FAILED(hr)) {
        CheckDeviceLost(hr, "pointer texture");
        char code[16];
        snprintf(code, sizeof(code), "0x%08lX", (unsigned long)hr);
        LOG_EVERY_MS(5000, LogLevel::Warning, "Renderer") << "Pointer texture failed: " << code;
        pointerSRV_.Reset();
        return;
    }
    pointerWidth_ = width;
    pointerHeight_ = height;
}

void D3D11Renderer::DrawPointer(const PointerSprite& pointer) {
    if (!pointerSRV_ || !pointerPixelShader_ || pointer.width != pointerWidth_ ||
        pointer.height != pointerHeight_) {
        return;
    }
    // The fullscreen-triangle vertex shader fills the viewport: a viewport the
    // size of the image draws it 1:1, also partly outside the window
    D3D11_VIEWPORT viewport = {};
    viewport.TopLeftX = static_cast<float>(pointer.x);
    viewport.TopLeftY = static_cast<float>(pointer.y);
    viewport.Width    = static_cast<float>(pointer.width);
    viewport.Height   = static_cast<float>(pointer.height);
    viewport.MaxDepth = 1.0f;

    const float blendFactor[4] = { 0, 0, 0, 0 };
    context_->OMSetRenderTargets(1, rtv_.GetAddressOf(), nullptr);   // Direct2D may have drawn in between
    context_->OMSetBlendState(pointerBlend_.Get(), blendFactor, 0xFFFFFFFF);
    context_->RSSetViewports(1, &viewport);
    context_->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    context_->IASetInputLayout(nullptr);
    context_->VSSetShader(vertexShader_.Get(), nullptr, 0);
    context_->PSSetShader(pointerPixelShader_.Get(), nullptr, 0);
    context_->PSSetShaderResources(0, 1, pointerSRV_.GetAddressOf());
    context_->PSSetSamplers(0, 1, pointerSampler_.GetAddressOf());
    context_->Draw(3, 0);

    // The video and test pattern draw opaque
    ID3D11ShaderResourceView* none = nullptr;
    context_->PSSetShaderResources(0, 1, &none);
    context_->OMSetBlendState(nullptr, blendFactor, 0xFFFFFFFF);
}

// =============================================================================
// Direct2D text (called between BeginDraw and EndDraw)
// =============================================================================

void D3D11Renderer::DrawStatusCard(const StatusCard& status, bool overVideo) {
    // As Windows 11's dark dialogs: neutral greys, a thin border, no accent lines
    ComPtr<ID2D1SolidColorBrush> titleBrush, bodyBrush, footerBrush, cardBrush, borderBrush;
    d2dContext_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f), &titleBrush);
    d2dContext_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.78f), &bodyBrush);
    d2dContext_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.50f), &footerBrush);
    d2dContext_->CreateSolidColorBrush(D2D1::ColorF(0.125f, 0.125f, 0.13f, overVideo ? 0.94f : 1.0f), &cardBrush);
    d2dContext_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.08f), &borderBrush);

    // In 100 % units: the transform scales them to the screen
    const float w = width_ / uiScale_, h = height_ / uiScale_;
    const float cardWidth = (std::min)(560.0f, w - 40.0f);
    const float padding = 32.0f;

    // Measure the body so the card fits it
    ComPtr<IDWriteTextLayout> body;
    float bodyHeight = 0;
    if (!status.body.empty() &&
        SUCCEEDED(dwriteFactory_->CreateTextLayout(status.body.c_str(), (UINT32)status.body.size(),
                                                   statusBodyFormat_.Get(), cardWidth - 2 * padding,
                                                   h, &body))) {
        DWRITE_TEXT_METRICS m{};
        body->GetMetrics(&m);
        bodyHeight = m.height;
    }
    const float titleHeight = 40.0f;
    // The list of Macs under the body (DEVICES.md D1); its rows get lower
    // when the window is too short for them
    const float rowCount = static_cast<float>(status.rows.size());
    const float listGap = status.rows.empty() ? 0.0f : 16.0f;
    const float fixedHeight = padding + titleHeight + 10.0f + bodyHeight + listGap + padding;
    // Rows with a line under the name (the list of Macs) are taller
    const bool twoLines = std::any_of(status.rows.begin(), status.rows.end(),
                                      [](const StatusRow& r) { return !r.below.empty(); });
    const float tallest = twoLines ? 58.0f : 40.0f, lowest = twoLines ? 44.0f : 26.0f;
    float rowHeight = tallest;
    if (!status.rows.empty()) {
        const float room = h - 72.0f - fixedHeight;   // the footer keeps the bottom 56
        rowHeight = (std::max)(lowest, (std::min)(tallest, room / rowCount));
    }
    const float cardHeight = fixedHeight + rowHeight * rowCount;
    const float left = (w - cardWidth) / 2.0f, top = (h - cardHeight) / 2.0f;

    const D2D1_ROUNDED_RECT card =
        D2D1::RoundedRect(D2D1::RectF(left, top, left + cardWidth, top + cardHeight), 10.0f, 10.0f);
    d2dContext_->FillRoundedRectangle(card, cardBrush.Get());
    d2dContext_->DrawRoundedRectangle(card, borderBrush.Get(), 1.0f);
    d2dContext_->DrawText(status.title.c_str(), (UINT32)status.title.size(), statusTitleFormat_.Get(),
                          D2D1::RectF(left + padding, top + padding, left + cardWidth - padding,
                                      top + padding + titleHeight),
                          titleBrush.Get());
    if (body) {
        d2dContext_->DrawTextLayout(D2D1::Point2F(left + padding, top + padding + titleHeight + 10.0f),
                                    body.Get(), bodyBrush.Get());
    }

    // The list: number, name (cut with "…"), address on the right
    ComPtr<ID2D1SolidColorBrush> highlightBrush;
    if (!status.rows.empty()) {
        d2dContext_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.10f), &highlightBrush);
    }
    const float rowLeft = left + 16.0f, rowRight = left + cardWidth - 16.0f;
    const float keyWidth = 28.0f, inset = 12.0f;
    float y = top + padding + titleHeight + 10.0f + bodyHeight + listGap;
    for (const StatusRow& row : status.rows) {
        const D2D1_RECT_F rect = D2D1::RectF(rowLeft, y, rowRight, y + rowHeight);
        y += rowHeight;
        statusRowRects_.push_back(D2D1::RectF(rect.left * uiScale_, rect.top * uiScale_,
                                              rect.right * uiScale_, rect.bottom * uiScale_));
        if (row.highlighted && highlightBrush) {
            d2dContext_->FillRoundedRectangle(
                D2D1::RoundedRect(D2D1::RectF(rect.left, rect.top + 2.0f, rect.right, rect.bottom - 2.0f), 6.0f, 6.0f),
                highlightBrush.Get());
        }
        ID2D1SolidColorBrush* nameBrush = row.highlighted ? titleBrush.Get() : bodyBrush.Get();
        // An icon goes where the number would be; the number then goes right
        const bool icon = row.icon != 0 && iconFormat_;
        if (icon) {
            const wchar_t glyph[2] = { row.icon, 0 };
            const D2D1_RECT_F at = D2D1::RectF(rect.left + inset, rect.top, rect.left + inset + keyWidth, rect.bottom);
            d2dContext_->DrawText(glyph, 1, iconFormat_.Get(), at, nameBrush);
            if (row.locked && smallIconFormat_) {
                const wchar_t lock[2] = { 0xE72E, 0 };
                const float mid = (rect.top + rect.bottom) / 2.0f;
                d2dContext_->DrawText(lock, 1, smallIconFormat_.Get(),
                                      D2D1::RectF(at.right - 8.0f, mid + 2.0f, at.right + 6.0f, mid + 16.0f), nameBrush);
            }
        }
        float keyRight = rect.right - inset;
        if (!row.key.empty()) {
            const D2D1_RECT_F at = icon && row.detail.empty()
                ? D2D1::RectF(rect.right - inset - keyWidth, rect.top, rect.right - inset, rect.bottom)
                : D2D1::RectF(rect.left + inset, rect.top, rect.left + inset + keyWidth, rect.bottom);
            if (!icon || row.detail.empty()) {
                d2dContext_->DrawText(row.key.c_str(), (UINT32)row.key.size(), statusRowKeyFormat_.Get(), at,
                                      footerBrush.Get());
                if (icon) keyRight = at.left;
            }
        }
        // The address first: the name gets the room that is left
        float detailWidth = 0;
        const float detailBox = (rect.right - rect.left) / 2.0f;
        ComPtr<IDWriteTextLayout> detail;
        if (!row.detail.empty() &&
            SUCCEEDED(dwriteFactory_->CreateTextLayout(row.detail.c_str(), (UINT32)row.detail.size(),
                                                       statusRowDetailFormat_.Get(), detailBox, rowHeight, &detail))) {
            DWRITE_TEXT_METRICS m{};
            detail->GetMetrics(&m);
            detailWidth = (std::min)(m.width, detailBox);
            d2dContext_->DrawTextLayout(D2D1::Point2F(rect.right - inset - detailBox, rect.top), detail.Get(),
                                        footerBrush.Get());
        }
        const float nameLeft = rect.left + inset + keyWidth + 8.0f;
        const float nameRight = (std::max)(nameLeft + 40.0f, (std::min)(keyRight, rect.right - inset - detailWidth) - 16.0f);
        if (row.below.empty()) {
            d2dContext_->DrawText(row.label.c_str(), (UINT32)row.label.size(), statusRowFormat_.Get(),
                                  D2D1::RectF(nameLeft, rect.top, nameRight, rect.bottom), nameBrush);
        } else {   // the name over the line under it, as in Windows' own lists
            const float mid = (rect.top + rect.bottom) / 2.0f;
            d2dContext_->DrawText(row.label.c_str(), (UINT32)row.label.size(), statusRowFormat_.Get(),
                                  D2D1::RectF(nameLeft, rect.top + 4.0f, nameRight, mid + 2.0f), nameBrush);
            d2dContext_->DrawText(row.below.c_str(), (UINT32)row.below.size(), statusRowBelowFormat_.Get(),
                                  D2D1::RectF(nameLeft, mid, nameRight, rect.bottom - 5.0f), footerBrush.Get());
        }
    }

    if (!status.footer.empty()) {
        d2dContext_->DrawText(status.footer.c_str(), (UINT32)status.footer.size(), statusFooterFormat_.Get(),
                              D2D1::RectF(20.0f, h - 44.0f, w - 20.0f, h - 12.0f), footerBrush.Get());
    }
}

void D3D11Renderer::DrawOverlay(const std::wstring& text) {
    // Lay the text out first so the panel fits it exactly
    const float margin = 12.0f, padding = 10.0f, titleHeight = 24.0f;
    ComPtr<IDWriteTextLayout> layout;
    if (FAILED(dwriteFactory_->CreateTextLayout(text.c_str(), static_cast<UINT32>(text.size()),
            statsTextFormat_.Get(), width_ / uiScale_, height_ / uiScale_, &layout))) {
        return;
    }
    DWRITE_TEXT_METRICS metrics{};
    layout->GetMetrics(&metrics);
    float panelWidth  = (std::max)(metrics.widthIncludingTrailingWhitespace, 400.0f) + 2 * padding;
    float panelHeight = metrics.height + titleHeight + 2 * padding;

    ComPtr<ID2D1SolidColorBrush> textBrush, bgBrush, dimBrush;
    d2dContext_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.95f), &textBrush);
    d2dContext_->CreateSolidColorBrush(D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.70f), &bgBrush);
    d2dContext_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.55f), &dimBrush);

    d2dContext_->FillRoundedRectangle(
        D2D1::RoundedRect(D2D1::RectF(margin, margin, margin + panelWidth, margin + panelHeight), 8.0f, 8.0f),
        bgBrush.Get());
    const wchar_t* title = L"Diagnostics  ·  F2 hides them";
    d2dContext_->DrawText(title, static_cast<UINT32>(wcslen(title)), titleTextFormat_.Get(),
                          D2D1::RectF(margin + padding, margin + 7, margin + panelWidth - padding,
                                      margin + titleHeight + 4),
                          dimBrush.Get());
    d2dContext_->DrawTextLayout(D2D1::Point2F(margin + padding, margin + titleHeight + padding),
                                layout.Get(), textBrush.Get());
}

void D3D11Renderer::DrawNotice(const std::wstring& text) {
    // A small dark panel at the top centre, as wide as the text (at most two
    // thirds of the screen)
    const float w = width_ / uiScale_, h = height_ / uiScale_;
    const float padX = 18.0f, padY = 10.0f, top = 18.0f;
    const float maxText = (std::max)(200.0f, w * 2.0f / 3.0f - 2 * padX);
    ComPtr<IDWriteTextLayout> layout;
    if (FAILED(dwriteFactory_->CreateTextLayout(text.c_str(), static_cast<UINT32>(text.size()), noticeFormat_.Get(),
                                                maxText, h, &layout))) {
        return;
    }
    DWRITE_TEXT_METRICS metrics{};
    layout->GetMetrics(&metrics);
    const float textWidth = (std::min)(maxText, metrics.widthIncludingTrailingWhitespace + 1.0f);
    layout->SetMaxWidth(textWidth);   // centred lines within the panel
    layout->GetMetrics(&metrics);
    const float panelW = textWidth + 2 * padX, panelH = metrics.height + 2 * padY;
    const float left = (w - panelW) / 2.0f;
    ComPtr<ID2D1SolidColorBrush> textBrush, bgBrush, borderBrush;
    d2dContext_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.96f), &textBrush);
    d2dContext_->CreateSolidColorBrush(D2D1::ColorF(0.13f, 0.13f, 0.14f, 0.92f), &bgBrush);
    d2dContext_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.10f), &borderBrush);
    const D2D1_ROUNDED_RECT panel =
        D2D1::RoundedRect(D2D1::RectF(left, top, left + panelW, top + panelH), 8.0f, 8.0f);
    d2dContext_->FillRoundedRectangle(panel, bgBrush.Get());
    d2dContext_->DrawRoundedRectangle(panel, borderBrush.Get(), 1.0f);
    d2dContext_->DrawTextLayout(D2D1::Point2F(left + padX, top + padY), layout.Get(), textBrush.Get());
}

// =============================================================================
// Frame statistics (Phase 16)
// =============================================================================

bool D3D11Renderer::WaitForFrameSlot(DWORD timeoutMs) {
    if (!frameLatencyWaitable_ || deviceLost_) return true;
    return WaitForSingleObjectEx(frameLatencyWaitable_, timeoutMs, TRUE) == WAIT_OBJECT_0;
}

bool D3D11Renderer::GetLastPresentCount(uint32_t& presentCount) const {
    if (!swapChain_ || deviceLost_) return false;
    UINT count = 0;
    if (FAILED(swapChain_->GetLastPresentCount(&count))) return false;
    presentCount = count;
    return true;
}

bool D3D11Renderer::GetLastDisplayedPresent(uint32_t& presentCount, int64_t& displayUs) const {
    if (!swapChain_ || deviceLost_) return false;
    // Flip-model swap chains report statistics in windowed mode too. Fails with
    // DXGI_ERROR_FRAME_STATISTICS_DISJOINT around mode changes — just skip.
    DXGI_FRAME_STATISTICS stats{};
    if (FAILED(swapChain_->GetFrameStatistics(&stats)) || stats.SyncQPCTime.QuadPart == 0) {
        return false;
    }
    presentCount = stats.PresentCount;
    displayUs = PipelineClock::QpcToUs(stats.SyncQPCTime.QuadPart);
    return true;
}

// =============================================================================
// NV12 GPU Video Rendering
// =============================================================================

void D3D11Renderer::CreateNV12Resources() {
    // Bilinear sampler for Y and UV textures (exact at texel centres: 1:1 stays 1:1)
    D3D11_SAMPLER_DESC samplerDesc = {};
    samplerDesc.Filter   = D3D11_FILTER_MIN_MAG_MIP_LINEAR;
    samplerDesc.AddressU = D3D11_TEXTURE_ADDRESS_CLAMP;
    samplerDesc.AddressV = D3D11_TEXTURE_ADDRESS_CLAMP;
    samplerDesc.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
    device_->CreateSamplerState(&samplerDesc, &videoSampler_);

    D3D11_BUFFER_DESC cbd = {};
    cbd.ByteWidth = sizeof(VideoConstantsData);
    cbd.Usage     = D3D11_USAGE_DEFAULT;
    cbd.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    device_->CreateBuffer(&cbd, nullptr, &videoConstants_);
    videoConstantsData_.uvScale[0] = videoConstantsData_.uvScale[1] = 1.0f;
    videoConstantsData_.texSize[0] = videoConstantsData_.texSize[1] = 1.0f;
    SetVideoColor(VideoColor{}, 0);   // full-range BT.709 until the stream says otherwise

    // YCbCr → RGB, 1:1 or scaled (VideoShaders.h)
    const std::string direct = VideoShaders::Direct(), scaled = VideoShaders::Scaled();

    auto compile = [&](const std::string& source, const char* name, ComPtr<ID3D11PixelShader>& out) {
        ComPtr<ID3DBlob> psBlob, errBlob;
        HRESULT hr = D3DCompile(source.c_str(), source.size(), name,
            nullptr, nullptr, "main", ShaderProfile("ps").c_str(), 0, 0, &psBlob, &errBlob);
        if (FAILED(hr)) {
            LOGF_ERROR("Renderer", "%s shader compilation failed: %s", name,
                       errBlob ? static_cast<const char*>(errBlob->GetBufferPointer()) : "(no message)");
            return;
        }
        device_->CreatePixelShader(psBlob->GetBufferPointer(), psBlob->GetBufferSize(), nullptr, &out);
    };
    compile(direct, "nv12PS", nv12PixelShader_);
    compile(scaled, "nv12ScaledPS", nv12ScaledPixelShader_);   // without it: the 1:1 one, bilinear
    // Colour from brightness (1.1.3): all three, or none
    compile(VideoShaders::FitLines(), "fitLinesPS", fitLinesPixelShader_);
    compile(VideoShaders::DirectFromBrightness(), "nv12FromBrightnessPS", nv12FromBrightnessPixelShader_);
    compile(VideoShaders::ScaledFromBrightness(), "nv12ScaledFromBrightnessPS", nv12ScaledFromBrightnessPixelShader_);
    if (!fitLinesPixelShader_ || !nv12FromBrightnessPixelShader_ || !nv12ScaledFromBrightnessPixelShader_) {
        fitLinesPixelShader_.Reset();
        nv12FromBrightnessPixelShader_.Reset();
        nv12ScaledFromBrightnessPixelShader_.Reset();
        LOGF_WARN("Renderer", "Colour from brightness is off: its shaders did not compile (colour drawn bilinear)");
    }
}

// Colour from brightness (1.1.3): the two small targets, one texel a colour sample of the picture
bool D3D11Renderer::EnsureFitTextures(uint32_t cellsW, uint32_t cellsH) {
    if (!fitLinesPixelShader_ || fitTargetsFailed_ || cellsW == 0 || cellsH == 0) return false;
    if (fitLineSRV_ && fitHowSRV_ && cellsW == fitCellsW_ && cellsH == fitCellsH_) return true;
    fitLineTexture_.Reset(); fitHowTexture_.Reset();
    fitLineRTV_.Reset(); fitHowRTV_.Reset();
    fitLineSRV_.Reset(); fitHowSRV_.Reset();
    fitCellsW_ = fitCellsH_ = 0;
    D3D11_TEXTURE2D_DESC desc = {};
    desc.Width = cellsW;
    desc.Height = cellsH;
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
    desc.Format = DXGI_FORMAT_R16G16B16A16_FLOAT;   // Cb: a, b; Cr: a, b
    HRESULT hr = device_->CreateTexture2D(&desc, nullptr, &fitLineTexture_);
    desc.Format = DXGI_FORMAT_R16G16_FLOAT;         // how well each fits
    if (SUCCEEDED(hr)) hr = device_->CreateTexture2D(&desc, nullptr, &fitHowTexture_);
    if (SUCCEEDED(hr)) hr = device_->CreateRenderTargetView(fitLineTexture_.Get(), nullptr, &fitLineRTV_);
    if (SUCCEEDED(hr)) hr = device_->CreateRenderTargetView(fitHowTexture_.Get(), nullptr, &fitHowRTV_);
    if (SUCCEEDED(hr)) hr = device_->CreateShaderResourceView(fitLineTexture_.Get(), nullptr, &fitLineSRV_);
    if (SUCCEEDED(hr)) hr = device_->CreateShaderResourceView(fitHowTexture_.Get(), nullptr, &fitHowSRV_);
    if (FAILED(hr)) {
        CheckDeviceLost(hr, "CreateTexture2D (colour from brightness)");
        LOGF_WARN("Renderer", "Colour from brightness is off: no %ux%u targets (0x%08lX)", cellsW, cellsH, (unsigned long)hr);
        fitLineSRV_.Reset(); fitHowSRV_.Reset();
        fitTargetsFailed_ = true;
        return false;
    }
    fitCellsW_ = cellsW;
    fitCellsH_ = cellsH;
    if (!fromBrightnessLogged_) {
        LOGF_INFO("Renderer", "Colour from brightness: on (lines fitted for %ux%u colour samples a frame)", cellsW, cellsH);
        fromBrightnessLogged_ = true;
    }
    return true;
}

// Colour from brightness: the lines, one a colour sample, before the picture is drawn
void D3D11Renderer::FitColourLines() {
    ID3D11RenderTargetView* targets[2] = { fitLineRTV_.Get(), fitHowRTV_.Get() };
    context_->OMSetRenderTargets(2, targets, nullptr);
    D3D11_VIEWPORT cells = {};
    cells.Width = static_cast<float>(fitCellsW_);
    cells.Height = static_cast<float>(fitCellsH_);
    cells.MaxDepth = 1.0f;
    context_->RSSetViewports(1, &cells);
    context_->VSSetShader(vertexShader_.Get(), nullptr, 0);
    context_->PSSetShader(fitLinesPixelShader_.Get(), nullptr, 0);
    context_->PSSetConstantBuffers(1, 1, videoConstants_.GetAddressOf());
    ID3D11ShaderResourceView* srvs[2] = { frameYSRV_.Get(), frameUVSRV_.Get() };
    context_->PSSetShaderResources(0, 2, srvs);
    context_->PSSetSamplers(0, 1, videoSampler_.GetAddressOf());
    context_->Draw(3, 0);
    ID3D11ShaderResourceView* noSRVs[2] = { nullptr, nullptr };
    context_->PSSetShaderResources(0, 2, noSRVs);
    // Back to the window (the targets are read next)
    context_->OMSetRenderTargets(1, rtv_.GetAddressOf(), nullptr);
}

void D3D11Renderer::EnsureNV12Textures(uint32_t width, uint32_t height) {
    uint32_t evenHeightWanted = (height + 1) & ~1;
    if (yTexture_) {
        D3D11_TEXTURE2D_DESC have;
        yTexture_->GetDesc(&have);
        if (have.Width == width && have.Height == evenHeightWanted) return;
    }

    yTexture_.Reset();
    uvTexture_.Reset();
    ySRV_.Reset();
    uvSRV_.Reset();

    uint32_t evenHeight = (height + 1) & ~1;  // NV12 needs even height

    // Y plane: full resolution, R8_UNORM (one byte per pixel)
    D3D11_TEXTURE2D_DESC yDesc = {};
    yDesc.Width  = width;
    yDesc.Height = evenHeight;
    yDesc.MipLevels = 1;
    yDesc.ArraySize = 1;
    yDesc.Format = DXGI_FORMAT_R8_UNORM;
    yDesc.SampleDesc.Count = 1;
    yDesc.Usage = D3D11_USAGE_DYNAMIC;
    yDesc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    yDesc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;

    HRESULT hr = device_->CreateTexture2D(&yDesc, nullptr, &yTexture_);
    if (FAILED(hr)) return;

    // UV plane: half width, half height, R8G8_UNORM (U+V interleaved)
    D3D11_TEXTURE2D_DESC uvDesc = yDesc;
    uvDesc.Width  = width / 2;
    uvDesc.Height = evenHeight / 2;
    uvDesc.Format = DXGI_FORMAT_R8G8_UNORM;

    hr = device_->CreateTexture2D(&uvDesc, nullptr, &uvTexture_);
    if (FAILED(hr)) return;

    // Create SRVs
    D3D11_SHADER_RESOURCE_VIEW_DESC srvDesc = {};
    srvDesc.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D;
    srvDesc.Texture2D.MipLevels = 1;

    srvDesc.Format = DXGI_FORMAT_R8_UNORM;
    hr = device_->CreateShaderResourceView(yTexture_.Get(), &srvDesc, &ySRV_);
    if (FAILED(hr)) return;

    srvDesc.Format = DXGI_FORMAT_R8G8_UNORM;
    hr = device_->CreateShaderResourceView(uvTexture_.Get(), &srvDesc, &uvSRV_);
    if (FAILED(hr)) return;

    LOGF_DEBUG("Renderer", "NV12 textures: Y=%ux%u, UV=%ux%u",
        width, evenHeight, width/2, evenHeight/2);
}

void D3D11Renderer::UpdateFrameNV12(const uint8_t* yData, const uint8_t* uvData,
                                     int nv12Stride, uint32_t frameWidth,
                                     uint32_t frameHeight) {
    if (deviceLost_) return;
    EnsureNV12Textures(frameWidth, frameHeight);
    if (!yTexture_ || !uvTexture_) return;

    uint32_t evenHeight = (frameHeight + 1) & ~1;

    // Upload Y plane
    D3D11_MAPPED_SUBRESOURCE mapped;
    HRESULT hr = context_->Map(yTexture_.Get(), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped);
    if (SUCCEEDED(hr)) {
        for (uint32_t row = 0; row < frameHeight; row++) {
            memcpy(
                static_cast<uint8_t*>(mapped.pData) + row * mapped.RowPitch,
                yData + row * nv12Stride,
                frameWidth
            );
        }
        // Fill padding rows with black (Y=0 for full-range) to avoid green line
        for (uint32_t row = frameHeight; row < evenHeight; row++) {
            memset(
                static_cast<uint8_t*>(mapped.pData) + row * mapped.RowPitch,
                0, frameWidth
            );
        }
        context_->Unmap(yTexture_.Get(), 0);
    }

    // Upload UV plane
    hr = context_->Map(uvTexture_.Get(), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped);
    if (SUCCEEDED(hr)) {
        uint32_t uvHeight = evenHeight / 2;
        uint32_t uvDataRows = (frameHeight + 1) / 2;  // Actual UV rows with data
        for (uint32_t row = 0; row < uvDataRows; row++) {
            memcpy(
                static_cast<uint8_t*>(mapped.pData) + row * mapped.RowPitch,
                uvData + row * nv12Stride,
                frameWidth
            );
        }
        // Fill UV padding rows with neutral chroma (128=0.5 → no color)
        for (uint32_t row = uvDataRows; row < uvHeight; row++) {
            memset(
                static_cast<uint8_t*>(mapped.pData) + row * mapped.RowPitch,
                128, frameWidth
            );
        }
        context_->Unmap(uvTexture_.Get(), 0);
    }

    nv12Width_ = frameWidth;
    nv12Height_ = frameHeight;
    frameYSRV_ = ySRV_;
    frameUVSRV_ = uvSRV_;
    SetVideoTexture(frameWidth, evenHeight, frameWidth, frameHeight);
    hasVideoFrame_ = true;
}

void D3D11Renderer::SetVideoTexture(uint32_t textureW, uint32_t textureH, uint32_t frameW, uint32_t frameH) {
    if (textureW == 0 || textureH == 0) return;
    const float x = static_cast<float>(frameW) / static_cast<float>(textureW);
    const float y = static_cast<float>(frameH) / static_cast<float>(textureH);
    const float cellsW = static_cast<float>(frameW / 2), cellsH = static_cast<float>(frameH / 2);
    if (textureW == textureW_ && textureH == textureH_ && x == videoConstantsData_.uvScale[0] &&
        y == videoConstantsData_.uvScale[1] && cellsW == videoConstantsData_.chromaCells[0] &&
        cellsH == videoConstantsData_.chromaCells[1]) return;
    textureW_ = textureW;
    textureH_ = textureH;
    VideoConstantsData& d = videoConstantsData_;
    d.uvScale[0] = x;
    d.uvScale[1] = y;
    d.chromaCells[0] = cellsW;   // 1.1.3: colour from brightness
    d.chromaCells[1] = cellsH;
    d.texSize[0] = static_cast<float>(textureW);
    d.texSize[1] = static_cast<float>(textureH);
    d.chromaShift[0] = chromaShiftPx_[0] / static_cast<float>(textureW);
    d.chromaShift[1] = chromaShiftPx_[1] / static_cast<float>(textureH);
    UploadVideoConstants();
}

void D3D11Renderer::SetVideoColor(const VideoColor& color, uint32_t height) {
    const VideoColorConstants k = ColorConstantsFor(color, height);
    VideoConstantsData& d = videoConstantsData_;
    d.yOffset = k.yOffset;
    d.yScale = k.yScale;
    d.cOffset = k.cOffset;
    d.cScale = k.cScale;
    d.crR = k.crR;
    d.cbG = k.cbG;
    d.crG = k.crG;
    d.cbB = k.cbB;
    const ChromaShift shift = ChromaShiftFor(color);   // R12
    chromaShiftPx_[0] = shift.x;
    chromaShiftPx_[1] = shift.y;
    if (textureW_ > 0 && textureH_ > 0) {
        d.chromaShift[0] = shift.x / static_cast<float>(textureW_);
        d.chromaShift[1] = shift.y / static_cast<float>(textureH_);
    }
    UploadVideoConstants();
}

void D3D11Renderer::UploadVideoConstants() {
    if (!videoConstants_ || deviceLost_) return;
    context_->UpdateSubresource(videoConstants_.Get(), 0, nullptr, &videoConstantsData_, 0, 0);
}

bool D3D11Renderer::UpdateFrameTexture(ID3D11Texture2D* source, UINT subresource,
                                       uint32_t frameWidth, uint32_t frameHeight) {
    if (deviceLost_ || !source) return false;

    D3D11_TEXTURE2D_DESC srcDesc;
    source->GetDesc(&srcDesc);
    if (srcDesc.Format != DXGI_FORMAT_NV12) return false;

    // Our copy target: same size as the decoder surface so a whole-subresource
    // copy is valid; the shader crops the padding with uvScale
    D3D11_TEXTURE2D_DESC have{};
    if (hwTexture_) hwTexture_->GetDesc(&have);
    if (!hwTexture_ || have.Width != srcDesc.Width || have.Height != srcDesc.Height) {
        hwTexture_.Reset();
        hwYSRV_.Reset();
        hwUVSRV_.Reset();

        D3D11_TEXTURE2D_DESC desc = {};
        desc.Width = srcDesc.Width;
        desc.Height = srcDesc.Height;
        desc.MipLevels = 1;
        desc.ArraySize = 1;
        desc.Format = DXGI_FORMAT_NV12;
        desc.SampleDesc.Count = 1;
        desc.Usage = D3D11_USAGE_DEFAULT;
        desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        HRESULT hr = device_->CreateTexture2D(&desc, nullptr, &hwTexture_);
        if (FAILED(hr)) {
            CheckDeviceLost(hr, "CreateTexture2D (NV12)");
            return false;
        }

        // Plane views: R8 = luma (full size), R8G8 = interleaved chroma (half size)
        D3D11_SHADER_RESOURCE_VIEW_DESC srv = {};
        srv.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D;
        srv.Texture2D.MipLevels = 1;
        srv.Format = DXGI_FORMAT_R8_UNORM;
        if (FAILED(device_->CreateShaderResourceView(hwTexture_.Get(), &srv, &hwYSRV_))) return false;
        srv.Format = DXGI_FORMAT_R8G8_UNORM;
        if (FAILED(device_->CreateShaderResourceView(hwTexture_.Get(), &srv, &hwUVSRV_))) return false;

        LOGF_INFO("Renderer", "Hardware frame texture: %ux%u NV12 (picture %ux%u)",
               srcDesc.Width, srcDesc.Height, frameWidth, frameHeight);
    }

    // Copy before the decoder reuses its surface — stays on the GPU
    context_->CopySubresourceRegion(hwTexture_.Get(), 0, 0, 0, 0, source, subresource, nullptr);

    nv12Width_ = frameWidth;
    nv12Height_ = frameHeight;
    frameYSRV_ = hwYSRV_;
    frameUVSRV_ = hwUVSRV_;
    SetVideoTexture(srcDesc.Width, srcDesc.Height, frameWidth, frameHeight);
    hasVideoFrame_ = true;
    return true;
}
