# Ecosys Virtual Camera Media Source

This project is the COM-hosted Media Foundation media source behind the Ecosys
Continuity Camera. The main Ecosys app registers it with Windows 11 through
`MFCreateVirtualCamera(MFVirtualCameraType_SoftwareCameraSource,
MFVirtualCameraLifetime_Session, MFVirtualCameraAccess_CurrentUser, ...)` using
the CLSID from `VirtualCameraContract.SourceClsid`.

## How it works

- `Activator.cs` is the COM class registered under the contract CLSID. The
  Windows Camera Frame Server activates it and asks for `IMFMediaSourceEx` or
  `IMFMediaSource`.
- `MediaSource.cs` exposes one live video stream and queues Media Foundation
  events through `MFCreateEventQueue`. `MediaStream.cs` advertises a single
  `NV12` 1280x720 @ 15 fps media type and returns the newest frame on every
  `RequestSample` call.
- `SharedFrameReader.cs` reads the latest NV12 frame from the named shared
  memory region `VirtualCameraContract.SharedMemoryName` written by the Ecosys
  app. If the region is missing, has a different layout or is in the "black"
  state, the source emits a black NV12 frame (Y = 16, UV = 128), so no stale or
  garbage image is ever shown.
- No third-party NuGet package is used; `MFInterop.cs` contains the minimal
  hand-written Media Foundation COM interfaces and P/Invoke declarations.

The source runs through the .NET COM host (`EnableComHosting`). The COM host
is loaded into the process that consumes the camera (for example the Windows
Camera app, Teams or a browser), so it needs a .NET 8 runtime next to it. For a
self-contained build run:

```
dotnet publish windows/Ecosys.VirtualCamera.Source/Ecosys.VirtualCamera.Source.csproj `
  -c Release -r win-x64 --self-contained true -o dist/virtual-camera
```

## One-time registration (administrator)

The media source CLSID must be registered machine-wide, because several
processes load it:

```
regsvr32 Ecosys.VirtualCamera.Source.comhost.dll
```

Run this from an elevated prompt in the folder that contains
`Ecosys.VirtualCamera.Source.dll`, `Ecosys.VirtualCamera.Source.deps.json` and
`Ecosys.VirtualCamera.Source.runtimeconfig.json` (plus the runtime files for a
self-contained publish). Unregister with `regsvr32 /u`.

The Ecosys app creates the virtual camera with session lifetime and
current-user access, so no additional administrator rights are needed while
the app is running.

## Status

Builds with 0 warnings and 0 errors (`dotnet build ... -c Release
-p:EnableWindowsTargeting=true`). It has not been run on Windows 11 in this
sandbox; activation by the Camera Frame Server, camera enumeration in
consuming apps and frame delivery still need a physical Windows 11 machine.
