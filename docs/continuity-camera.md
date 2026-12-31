# Ecosys Continuity Camera (iPhone → Windows virtual camera)

Status: implemented in source for the iOS app, the Windows client and a new
Windows Media Foundation virtual camera source project (31 December 2026).
Rust core tests and the Windows cross-target build pass on Linux; the iOS code
could not be compiled (no Xcode) and nothing could be run on real Windows 11 /
iPhone hardware in this workspace. See "Verification" and "Open items".

## What it does

1. The iPhone captures the camera with `AVCaptureSession` and encodes H.264
   with `VTCompressionSession` (1280×720, 15 fps, ~2 Mbit/s, keyframe every
   30 frames, no frame reordering, Annex B byte stream with SPS/PPS in front of
   every keyframe).
2. The stream is sent as `video.frame` envelopes over the **existing
   Noise-XX-authenticated encrypted session** (WLAN/LAN transport on port
   53318, the same `ecosys/1` framing and Rust validation as text/files). There
   is no new plaintext channel and no second crypto implementation. The SAS
   code/pairing flow is unchanged and stays visible on both sides.
3. The Windows client reassembles and decodes the H.264 access units with the
   Media Foundation H.264 decoder MFT into NV12 frames, shows them in a local
   preview and publishes them into a named shared-memory region.
4. The Windows 11 Media Foundation virtual camera (registered by the Ecosys
   app with `MFCreateVirtualCamera`) is backed by a small COM-hosted media
   source (`Ecosys.VirtualCamera.Source`) that reads the latest NV12 frame from
   that shared memory. Other programs (Zoom, Teams, browsers, Camera app)
   select it as "Ecosys Continuity-Kamera".

Control flow: the Windows user connects to the iPhone through the existing
device list (WLAN entry, Noise XX + SAS as before), selects it on the new
"Kamera" page and presses "Übertragung starten". Windows sends an encrypted
`video.request {active:true}`; the iPhone starts capture and replies with
`video.start` + `video.frame` chunks. "Übertragung stoppen" sends
`video.request {active:false}`; the iPhone stops and sends `video.stop`.
The iPhone also has its own camera card with local start/stop and local
preview. Capture starts only on a secure session over WLAN; BLE is rejected as
too slow. Capture stops immediately when the app is not active (Share Sheet,
lock screen, app switch) or when the secure session ends. The Share Extension
does not link the camera code.

## Protocol additions (Rust core, minimal)

`core/src/message.rs` adds four `ecosys/1` message kinds, validated with the
same strict payload rules as the existing kinds:

| Type | Payload | Direction |
|---|---|---|
| `video.request` | `{"active": bool}` | Windows → iPhone |
| `video.start` | `{"streamId", "codec":"h264"\|"hevc", "width", "height", "fps"}` | iPhone → Windows |
| `video.frame` | `{"streamId", "frameId", "chunkIndex", "chunkCount", "keyframe", "timestampMs", "data": base64}` | iPhone → Windows |
| `video.stop` | `{"streamId"}` | iPhone → Windows |

Bounds: stream ID ≤ 128 chars of `[A-Za-z0-9_.:-]`; width 160–3840, height
120–2160, fps 1–60; chunk count 1–64, chunk index < chunk count; raw chunk
≤ 24 KiB (base64 ≤ 32 KiB, so the envelope stays below the 60 KiB limit);
timestampMs < 24 h; Base64 alphabet/alignment checked in Rust and again in C#.

New FFI export on both ABIs: `ecosys_ios_encode_video_message` /
`ecosys_windows_encode_video_message` (whitelisted `video.*` types, sender
derived from the local Noise static key, payload validated by the inbound
parser before encryption). Swift wraps it in
`IOSNoiseMessageEncoder.videoMessage`, C# in
`NativeNoise.EncodeVideoMessage`. The Rust change is additive and small so it
does not block parallel work in other chats.

## iOS details

- `ios/Ecosys/ContinuityCameraProtocol.swift`: pure helpers — AVCC→Annex B
  conversion, SPS/PPS extraction and keyframe prefixing, 24 KiB chunking,
  payload builders, `video.request` parsing and the German/English text
  selector.
- `ios/Ecosys/ContinuityCamera.swift`: `ContinuityCameraController`
  (AVCaptureSession, VTCompressionSession, bounded in-flight frames = 2 with
  non-keyframe dropping, foreground-only capture, WLAN requirement, camera
  permission handling via `AVCaptureDevice.requestAccess`).
- `ios/Ecosys/ContinuityCameraView.swift`: themed SwiftUI card with local
  camera preview (`AVCaptureVideoPreviewLayer`), LIVE badge, frame counters,
  start/stop and hint text.
- `ios/Ecosys/Info.plist`: `NSCameraUsageDescription` added. `UIBackgroundModes`
  unchanged — no background capture.
- `BluetoothManager` only gains `onVideoMessage` and routes `video.*` payloads
  after Rust validation; `ContentView` owns the camera controller and stops it
  on `scenePhase != .active` and on session changes.
- `ios/EcosysTests/ContinuityCameraTests.swift`: tests for the pure helpers.

Capture is landscape 1280×720 sensor output; the local preview rotates with the
device, the encoded stream does not.

## Windows details

- `windows/Ecosys.Windows/Camera/ContinuityCameraProtocol.cs`: bounded parsing
  and `VideoFrameChunkReassembler` (single frame, ordered chunks, 512 KiB cap,
  discards on gap/duplicate/oversize).
- `H264FrameDecoder.cs`: Media Foundation H.264 decoder MFT through hand-written
  COM interop (sync MFT, H.264 Annex B input, NV12 1280×720 output, low-latency
  attribute, stream-change renegotiation), plus `Nv12ToBgra` for the preview.
- `VirtualCameraFrameWriter.cs`: writes header (pixels first, header last) and
  NV12 frames into `Local\EcosysVirtualCamera.Frame.v1`; writes a black NV12
  frame (Y=16, UV=128) when there is no live signal.
- `ContinuityCameraController.cs`: sends the Rust-encoded `video.request`,
  drives decoder/black frame/virtual camera, throttles preview to ~15 fps,
  tracks FPS/frames, handles `video.start`/`video.frame`/`video.stop`,
  disconnect (`DetachPeer` → black frame + `Interrupted`) and a 5 s start
  timeout. The virtual camera keeps showing black until a new stream arrives.
- `VirtualCameraHost.cs`: checks Windows 11 support (`mfsensorgroup.dll`) and
  COM registration (HKLM CLSID), calls `MFCreateVirtualCamera` (software
  camera source, session lifetime, current user) and `IMFVirtualCamera`
  Start/Stop/Remove/Shutdown.
- `windows/Ecosys.Windows/UI/EcosysForm.cs` + `Icons.cs`: new "Kamera" page
  (Ctrl+6) with device picker (reuses the existing scan/connect pairing flow),
  preview, status pill, FPS/resolution/counters, start/stop button and an
  honest virtual-camera status card including the registration hint.
- `windows/Ecosys.SelfTest/Program.cs`: checks for request payload encoding,
  video.start parsing, canonical/bounded chunk Base64, chunk reassembly order
  and gaps, and NV12→BGRA conversion.
- UI strings on the new iOS/Windows surfaces are German by default and English
  when the device/app UI language is English; existing screens are unchanged.

## Why a Media Foundation virtual camera (and how it is built)

The Windows client is a .NET 8 WinForms app (`net8.0-windows10.0.19041.0`,
x64). A DirectShow source filter would need a full filter graph implementation
and would not be visible to Media Foundation consumers that modern browsers and
Teams use on Windows 11. The Windows 11 Media Foundation Virtual Camera API
(`MFCreateVirtualCamera`) is the supported system path: it works with the
Windows Camera app, Teams, Chrome/Edge (Image Capture) and other MF consumers.

`MFCreateVirtualCamera` requires the CLSID of a COM media source. Therefore
the solution has two parts and no third-party packages:

1. `windows/Ecosys.VirtualCamera.Source` — a .NET 8 COM-hosted
   (`EnableComHosting`) media source with hand-written Media Foundation COM
   interfaces (`IMFActivate`, `IMFMediaSourceEx`/`IMFMediaSource`,
   `IMFMediaStream2`/`IMFMediaStream`, `IMFAttributes`, event queue/sample
   creation via `mfplat.dll`). It exposes one NV12 1280×720 @ 15 fps stream and
   returns the latest shared-memory frame (or black) for every `RequestSample`.
   It links `VirtualCameraContract.cs` from the main app so both sides share
   the CLSID, shared-memory name and header layout.
2. `windows/Ecosys.Windows/Camera` — decodes H.264, writes the shared frame and
   creates/starts the virtual camera for the session.

The media source is loaded into consuming processes by the Windows Camera
Frame Server, so its COM host must be registered once, machine-wide, by an
administrator:

```
regsvr32 Ecosys.VirtualCamera.Source.comhost.dll
```

The published `Ecosys.VirtualCamera.Source` output (self-contained publish
recommended so no .NET runtime is required in the consuming process) must sit
next to the comhost DLL. The main app creates the camera with
`MFVirtualCameraLifetime_Session` and `CurrentUser`, so no admin rights are
needed while it runs. Without registration or on Windows 10, the preview and
receive path still work and the camera card shows a clear hint instead of
claiming the virtual camera is active.

Latency choices: WLAN TCP only, 1280×720 @ 15 fps, ~2 Mbit/s H.264 Main
profile without B-frames/reordering, forced IDR at start and every 2 s, 24 KiB
chunks (no extra JSON/Base64 round-trips beyond one per chunk), decoder low
latency attribute, bounded frame/chunk queues with dropping instead of
buffering. If the stream stalls or the phone disconnects, the shared memory is
switched to a black frame and the virtual camera stays available showing black
until a new stream starts.

## Verification

- `cargo test --manifest-path core/Cargo.toml`: 78 tests passed, including the
  new video message validation/encoding tests.
- `dotnet build windows/Ecosys.sln -c Release -p:EnableWindowsTargeting=true`
  and `dotnet build windows/Ecosys.SelfTest/Ecosys.SelfTest.csproj -c Release
  -p:EnableWindowsTargeting=true`: 0 warnings, 0 errors. The
  `Ecosys.VirtualCamera.Source` project produces `Ecosys.VirtualCamera.Source.comhost.dll`,
  `.dll`, `.deps.json` and `.runtimeconfig.json`.
- `ios/Ecosys/Info.plist` parses; `project.pbxproj` references/IDs were
  checked manually and are logically consistent.
- Not possible in this Linux sandbox: compiling or running Swift/Xcode code,
  running the Windows app or self-test binary (WinForms/Windows target),
  loading the COM media source, enumerating the virtual camera in Windows 11,
  real H.264 decoding, real device-to-device streaming and any physical
  measurement of end-to-end latency.

## Open items (must be checked on real hardware)

1. iOS build in Xcode (new Swift files, Xcode 15+/iOS 17 SDK), camera
   permission prompt and a real H.264 stream from an iPhone.
2. Windows 11: `regsvr32` the comhost (as admin), verify the Camera Frame
   Server activates the media source, "Ecosys Continuity-Kamera" appears in
   Windows Camera/Teams/Chrome, and frames flow without stutter. Main risks:
   COM activation/interface negotiation, the synchronous `RequestSample`
   delivery model, and whether the frame server expects a sample allocator.
3. Windows H.264 decoder MFT on real hardware (sync MFT enumeration, NV12
   output, stream change after the first SPS/PPS, timestamps).
4. Packaging: the Windows CI publish/installer currently does not include the
   `Ecosys.VirtualCamera.Source` output or run `regsvr32`; add that step and a
   firewall note for port 53318.
5. End-to-end latency measurement and tuning (bitrate/fps/keyframe interval),
   disconnect/reconnect loop testing, and orientation behaviour when the
   iPhone is held portrait.
