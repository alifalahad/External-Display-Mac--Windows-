#pragma once
// =============================================================================
// D3D11Renderer.h — Direct3D 11 GPU rendering pipeline
// =============================================================================
// Manages the D3D11 device, swap chain, shaders, and rendering.
// Renders an animated test pattern via GPU shader.
// Includes D2D1/DirectWrite overlay for on-screen diagnostics, and exposes DXGI
// frame statistics (when the frame actually reached the screen).
// =============================================================================

#include <d3d11.h>
#include <d2d1_1.h>
#include <dwrite.h>
#include <dxgi1_2.h>
#include <wrl/client.h>
#include <cstdint>
#include <string>
#include <vector>

#include "Renderer/RendererTypes.h"
#include "Renderer/VideoColor.h"

/// One row of the list on the status card (the Macs, DEVICES.md D1)
struct StatusRow {
    std::wstring key;        // "1"–"9", or empty
    std::wstring label;      // the Mac's name
    std::wstring detail;     // on the right
    std::wstring below;      // under the name, smaller (the list of Macs: two lines a row)
    wchar_t icon = 0;        // a Segoe Fluent Icons / MDL2 glyph before the name (0: none)
    bool locked = false;     // a small lock beside it: asks for a password
    bool highlighted = false;

    bool operator==(const StatusRow& o) const {
        return key == o.key && label == o.label && detail == o.detail && below == o.below && icon == o.icon &&
               locked == o.locked && highlighted == o.highlighted;
    }
    bool operator!=(const StatusRow& o) const { return !(*this == o); }
};

/// Centered message shown instead of (or over) the video: connecting,
/// pairing, waiting for the picture, errors, the list of Macs
struct StatusCard {
    std::wstring title;
    std::wstring body;
    std::wstring footer;     // key hints along the bottom edge
    std::vector<StatusRow> rows;   // a list to choose from, under the body

    bool operator==(const StatusCard& o) const {
        return title == o.title && body == o.body && footer == o.footer && rows == o.rows;
    }
    bool operator!=(const StatusCard& o) const { return !(*this == o); }
};

/// The Mac's pointer, drawn over everything (docs/SMOOTHNESS.md, step 1).
/// Window pixels; the size is the size of the image set with SetPointerImage.
struct PointerSprite {
    int x = 0, y = 0, width = 0, height = 0;

    bool operator==(const PointerSprite& o) const {
        return x == o.x && y == o.y && width == o.width && height == o.height;
    }
    bool operator!=(const PointerSprite& o) const { return !(*this == o); }
};

class D3D11Renderer {
public:
    /// Throws std::runtime_error naming the step and HRESULT that failed
    D3D11Renderer(HWND hwnd, int width, int height,
                  GpuPreference gpuPreference = GpuPreference::Default,
                  RendererMode mode = RendererMode::Full);
    ~D3D11Renderer();
    D3D11Renderer(const D3D11Renderer&) = delete;
    D3D11Renderer& operator=(const D3D11Renderer&) = delete;

    // Render one frame: video (or test pattern when there is neither video nor
    // a status card), optional status card, optional diagnostics text,
    // optional pointer on top. Presents with VSync. Call WaitForFrameSlot() first.
    /// notice: a short message over everything, top centre (ReceiverApp::showNotice)
    void Render(float time, float frameCount, const std::wstring* overlayText = nullptr,
                const StatusCard* status = nullptr, const PointerSprite* pointer = nullptr,
                const std::wstring* notice = nullptr);

    // ── Display path (docs/SMOOTHNESS.md, step 3) ──
    // Status card and overlay size: DPI / 96. Returns true when it changed.
    bool SetUiScale(float scale);
    // Present at once instead of on the next refresh (may tear). Only takes
    // effect when the swap chain allows tearing (CanPresentImmediately).
    void SetPresentImmediately(bool immediately) { presentImmediately_ = immediately; }
    bool CanPresentImmediately() const { return tearingAllowed_; }
    bool PresentsImmediately() const { return presentImmediately_ && tearingAllowed_; }

    // Pointer image: BGRA, premultiplied alpha, top row first, drawn 1:1
    void SetPointerImage(const uint8_t* bgra, int width, int height);
    // False when the pointer shader could not be created: then the pointer
    // must stay in the video
    bool CanDrawPointer() const { return pointerPixelShader_ != nullptr; }

    // Phase 17: block until the swap chain can take a frame without queueing
    // behind older ones (max frame latency 1). Rendering right after this —
    // with the newest picture — keeps Present→scan-out to about one refresh.
    // Returns false on timeout (render anyway).
    bool WaitForFrameSlot(DWORD timeoutMs);
    /// SCREENS.md S6: the swap chain's frame-latency handle (nullptr: none),
    /// for a loop that waits on two screens at once. Waiting on it takes the
    /// slot, as WaitForFrameSlot does.
    HANDLE FrameSlotHandle() const { return deviceLost_ ? nullptr : frameLatencyWaitable_; }

    // Present count of the most recent Present() (DXGI numbering)
    bool GetLastPresentCount(uint32_t& presentCount) const;

    // Most recent present the display has shown, and when (vblank, QPC µs).
    // False when the driver/compositor does not provide frame statistics.
    bool GetLastDisplayedPresent(uint32_t& presentCount, int64_t& displayUs) const;

    // Handle window resize
    void Resize(int width, int height);

    // Get GPU adapter name
    std::wstring GetAdapterName() const { return adapterName_; }
    RendererMode GetMode() const { return mode_; }
    bool HasOverlay() const { return overlayAvailable_; }

    // Software-decoded frame: upload NV12 Y and UV planes from system memory
    void UpdateFrameNV12(const uint8_t* yData, const uint8_t* uvData,
                         int nv12Stride, uint32_t frameWidth, uint32_t frameHeight);

    // Hardware-decoded frame: GPU→GPU copy of one NV12 texture slice
    // (the decoder's texture must come from GetDevice())
    bool UpdateFrameTexture(ID3D11Texture2D* source, UINT subresource,
                            uint32_t frameWidth, uint32_t frameHeight);

    // How the stream's YCbCr maps to RGB (from its SPS; docs/SMOOTHNESS.md,
    // step 4), and where its colour samples sit (ROADMAP R12). Until set:
    // full-range BT.709, colour beside every second brightness sample.
    void SetVideoColor(const VideoColor& color, uint32_t height);

    // Whether the last frame was drawn 1:1 (R12: the Mac sends this screen's
    // pixels) or scaled (bicubic), and at what size — for the F2 overlay
    bool VideoShownOneToOne() const { return videoOneToOne_; }
    float VideoShownWidth() const   { return videoShownW_; }

    // Device for the hardware decoder, or nullptr when it cannot decode into
    // textures this renderer can sample (no video support / no NV12 views)
    ID3D11Device* GetVideoDevice() const { return supportsHardwareVideo_ ? device_.Get() : nullptr; }

    // Whether we have a video frame to display
    bool HasVideoFrame() const { return hasVideoFrame_; }
    // Forget the last frame (the session ended): the status card is drawn on
    // the plain background again, and the next Mac's picture starts fresh
    void ClearVideoFrame();

    // The row of the status card's list under this window pixel (index in
    // StatusCard::rows), or -1. As last drawn.
    int StatusRowAt(int x, int y) const;

    // GPU removed/reset (driver update, TDR, hybrid GPU switch) or swap chain
    // could not be resized. The owner must destroy and recreate the renderer.
    bool IsDeviceLost() const { return deviceLost_; }

    // Print every GPU adapter (helps diagnose hybrid-GPU selection)
    static void LogAdapters();

private:
    template<typename T>
    using ComPtr = Microsoft::WRL::ComPtr<T>;

    void CreateDeviceAndSwapChain(HWND hwnd, int width, int height, GpuPreference pref);
    void CreateSwapChain(IDXGIFactory2* factory, HWND hwnd, int width, int height, bool tearingSupported);
    std::string ShaderProfile(const char* stage) const;   // "vs_5_0", "ps_4_0", ...
    void CheckDeviceLost(HRESULT hr, const char* operation);
    void CreateRenderTarget();
    void CompileShaders();
    void CreateConstantBuffer();
    void CreateD2DResources();
    void ReleaseRenderTarget();

    // ── D3D11 core ──
    ComPtr<ID3D11Device>           device_;
    ComPtr<ID3D11DeviceContext>    context_;
    ComPtr<IDXGISwapChain1>        swapChain_;
    ComPtr<ID3D11RenderTargetView> rtv_;
    ComPtr<ID3D11VertexShader>     vertexShader_;
    ComPtr<ID3D11PixelShader>      pixelShader_;
    ComPtr<ID3D11Buffer>           constantBuffer_;

    // ── D2D1/DirectWrite overlay ──
    ComPtr<ID2D1Factory1>          d2dFactory_;
    ComPtr<ID2D1Device>            d2dDevice_;
    ComPtr<ID2D1DeviceContext>     d2dContext_;
    ComPtr<IDWriteFactory>         dwriteFactory_;
    ComPtr<IDWriteTextFormat>      statsTextFormat_;
    ComPtr<IDWriteTextFormat>      titleTextFormat_;
    ComPtr<IDWriteTextFormat>      noticeFormat_;            // the notice over the picture
    ComPtr<IDWriteTextFormat>      statusTitleFormat_;
    ComPtr<IDWriteTextFormat>      statusBodyFormat_;
    ComPtr<IDWriteTextFormat>      statusFooterFormat_;
    ComPtr<IDWriteTextFormat>      statusRowFormat_;         // the list: name, left
    ComPtr<IDWriteTextFormat>      statusRowDetailFormat_;   // address, right
    ComPtr<IDWriteTextFormat>      statusRowKeyFormat_;      // its number
    ComPtr<IDWriteTextFormat>      statusRowBelowFormat_;    // the line under a name
    ComPtr<IDWriteTextFormat>      iconFormat_;              // Segoe Fluent Icons / MDL2 (null: no icons)
    ComPtr<IDWriteTextFormat>      smallIconFormat_;         // the lock
    ComPtr<IDWriteInlineObject>    statusRowEllipsis_;       // "…" for long names
    std::vector<D2D1_RECT_F>       statusRowRects_;          // as drawn, window pixels
    void DrawStatusCard(const StatusCard& status, bool overVideo);
    void DrawOverlay(const std::wstring& text);
    void DrawNotice(const std::wstring& text);
    ComPtr<ID2D1SolidColorBrush>   textBrush_;
    ComPtr<ID2D1SolidColorBrush>   bgBrush_;
    ComPtr<ID2D1SolidColorBrush>   accentBrush_;

    HWND hwnd_ = nullptr;
    RendererMode mode_ = RendererMode::Full;
    bool overlayAvailable_ = false;   // Direct2D/DirectWrite initialised
    int  width_  = 0;
    int  height_ = 0;
    std::wstring adapterName_;

    // ── NV12 GPU video rendering ──
    ComPtr<ID3D11Texture2D>          yTexture_;      // Y plane (R8_UNORM)
    ComPtr<ID3D11Texture2D>          uvTexture_;     // UV plane (R8G8_UNORM, half-res)
    ComPtr<ID3D11ShaderResourceView> ySRV_;
    ComPtr<ID3D11ShaderResourceView> uvSRV_;
    ComPtr<ID3D11SamplerState>       videoSampler_;
    ComPtr<ID3D11PixelShader>        nv12PixelShader_;         // 1:1 (R12)
    ComPtr<ID3D11PixelShader>        nv12ScaledPixelShader_;   // scaled: bicubic brightness (R12)
    // Colour from brightness (1.1.3, ChromaFromLuma.h): per colour sample, the line from
    // brightness to colour and how well it fits, made at the colour's resolution before the
    // picture is drawn; the picture's shaders then use it. Without them: bilinear colour.
    ComPtr<ID3D11PixelShader>        fitLinesPixelShader_;
    ComPtr<ID3D11PixelShader>        nv12FromBrightnessPixelShader_;         // 1:1
    ComPtr<ID3D11PixelShader>        nv12ScaledFromBrightnessPixelShader_;   // scaled
    ComPtr<ID3D11Texture2D>          fitLineTexture_, fitHowTexture_;
    ComPtr<ID3D11RenderTargetView>   fitLineRTV_, fitHowRTV_;
    ComPtr<ID3D11ShaderResourceView> fitLineSRV_, fitHowSRV_;
    uint32_t fitCellsW_ = 0, fitCellsH_ = 0;
    bool fromBrightnessLogged_ = false;
    bool fitTargetsFailed_ = false;   // not tried again every frame: colour stays bilinear
    bool EnsureFitTextures(uint32_t cellsW, uint32_t cellsH);
    void FitColourLines();
    bool  videoOneToOne_ = false;
    float videoShownW_ = 0.0f;
    uint32_t nv12Width_  = 0;
    uint32_t nv12Height_ = 0;
    bool hasVideoFrame_ = false;
    bool deviceLost_ = false;
    void CreateNV12Resources();
    void EnsureNV12Textures(uint32_t width, uint32_t height);
    // The frame's texture: its size in texels and the picture's part of it
    // (decoder surfaces are padded, e.g. 1088 rows for 1080)
    void SetVideoTexture(uint32_t textureW, uint32_t textureH, uint32_t frameW, uint32_t frameH);
    void UploadVideoConstants();
    float chromaShiftPx_[2] = { 0.5f, 0.0f };   // R12: where the colour samples sit, in brightness pixels
    uint32_t textureW_ = 0, textureH_ = 0;

    // Frame currently drawn: the software textures' views or the hardware
    // texture's views, whichever was updated last
    ComPtr<ID3D11ShaderResourceView> frameYSRV_;
    ComPtr<ID3D11ShaderResourceView> frameUVSRV_;
    ComPtr<ID3D11Buffer>             videoConstants_;
    // cbuffer VideoConstants in the NV12 shaders (64 bytes)
    struct VideoConstantsData {
        float uvScale[2];                 // crop the decoder's padding
        float yOffset, yScale;            // VideoColorConstants
        float cOffset, cScale, crR, cbG;
        float crG, cbB;
        float chromaShift[2];             // R12: the colour samples' place, in texture coordinates
        float texSize[2];                 // R12: the brightness texture in texels (bicubic)
        float chromaCells[2];             // 1.1.3: the picture's colour samples (colour from brightness)
    };
    static_assert(sizeof(VideoConstantsData) == 64, "matches the shaders' cbuffer");
    VideoConstantsData videoConstantsData_{};

    // Hardware decode target (NV12, same size as the decoder's surfaces)
    ComPtr<ID3D11Texture2D>          hwTexture_;
    ComPtr<ID3D11ShaderResourceView> hwYSRV_;
    ComPtr<ID3D11ShaderResourceView> hwUVSRV_;
    bool supportsHardwareVideo_ = false;

    // Frame latency (Phase 17)
    HANDLE frameLatencyWaitable_ = nullptr;
    UINT   swapChainFlags_ = 0;

    // Display path (step 3)
    float uiScale_ = 1.0f;
    bool  tearingAllowed_ = false;      // swap chain created with ALLOW_TEARING
    bool  presentImmediately_ = false;

    // Pointer (docs/SMOOTHNESS.md, step 1)
    void CreatePointerResources();
    void DrawPointer(const PointerSprite& pointer);
    ComPtr<ID3D11PixelShader>        pointerPixelShader_;
    ComPtr<ID3D11BlendState>         pointerBlend_;      // premultiplied alpha
    ComPtr<ID3D11SamplerState>       pointerSampler_;    // point: drawn 1:1
    ComPtr<ID3D11ShaderResourceView> pointerSRV_;
    int pointerWidth_ = 0, pointerHeight_ = 0;

    // Shader constant buffer layout (must be 16-byte aligned)
    struct alignas(16) ShaderConstants {
        float time;
        float resolutionX;
        float resolutionY;
        float frameCount;
    };
};
