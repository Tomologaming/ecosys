using System.Diagnostics;
using System.IO.Compression;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Ecosys.Windows.Security;
using Ecosys.Windows.Sync;

namespace Ecosys.Windows.Update;

public sealed record UpdateOperationResult(
    bool UpdateStarted,
    bool RequiresExit,
    string Message,
    string? Version = null);

/// <summary>
/// Checks GitHub Releases for a newer Windows package, verifies the Ed25519
/// project signature of the manifest and the package plus the SHA-256 digest,
/// and only then starts the helper process that replaces the app files.
/// Offline updates use the same checks on local files (for example from USB).
/// </summary>
public sealed class UpdateService
{
    public const string ManifestAssetName = "ecosys-update.json";
    public const string ManifestSignatureSuffix = ".sig";
    public const string ReleaseApiUrl = "https://api.github.com/repos/Tomologaming/ecosys/releases/latest";
    private static readonly HttpClient Http = CreateClient();

    private static HttpClient CreateClient()
    {
        var client = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("Ecosys-Windows-Updater/1.0");
        client.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
        return client;
    }

    public static string UpdatesDirectory => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Ecosys",
        "Updates");

    /// <summary>Checks the latest GitHub release and installs a newer signed package.</summary>
    public async Task<UpdateOperationResult> CheckAndInstallAsync(string currentVersion, CancellationToken cancellationToken)
    {
        try
        {
            using var response = await Http.GetAsync(ReleaseApiUrl, cancellationToken).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode)
                return new UpdateOperationResult(false, false, $"Update-Prüfung fehlgeschlagen (HTTP {(int)response.StatusCode}).");
            var body = await response.Content.ReadAsByteArrayAsync(cancellationToken).ConfigureAwait(false);
            using var release = JsonDocument.Parse(body);
            var root = release.RootElement;
            if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("assets", out var assetsElement) ||
                assetsElement.ValueKind != JsonValueKind.Array)
                return new UpdateOperationResult(false, false, "Release enthält keine Update-Dateien.");

            var releaseAssets = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (var asset in assetsElement.EnumerateArray())
            {
                if (asset.ValueKind != JsonValueKind.Object) continue;
                var name = Text(asset, "name");
                var url = Text(asset, "browser_download_url");
                if (!string.IsNullOrEmpty(name) && !string.IsNullOrEmpty(url))
                    releaseAssets[name] = url;
            }

            if (!releaseAssets.TryGetValue(ManifestAssetName, out var manifestUrl) ||
                !releaseAssets.TryGetValue(ManifestAssetName + ManifestSignatureSuffix, out var signatureUrl))
                return new UpdateOperationResult(false, false, "Release enthält kein signiertes Update-Manifest.");

            var manifestBytes = await DownloadBytesAsync(manifestUrl, cancellationToken).ConfigureAwait(false);
            var manifestSignature = Encoding.UTF8.GetString(await DownloadBytesAsync(signatureUrl, cancellationToken).ConfigureAwait(false));
            if (!NativeNoise.VerifyProjectSignature(manifestBytes, manifestSignature))
                return new UpdateOperationResult(false, false, "Update-Manifest hat eine ungültige Signatur. Installation abgebrochen.");

            if (!TryParseManifest(manifestBytes, out var manifest, out var parseError) || manifest is null)
                return new UpdateOperationResult(false, false, parseError ?? "Update-Manifest ist ungültig.");

            if (!string.Equals(manifest.Platform, "windows", StringComparison.Ordinal))
                return new UpdateOperationResult(false, false, "Update-Manifest gilt nicht für Windows.");
            if (!IsNewerVersion(manifest.Version, currentVersion))
                return new UpdateOperationResult(false, false, $"Ecosys {currentVersion} ist aktuell.", currentVersion);

            var windowsAsset = manifest.Assets.FirstOrDefault(item => item.Name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase));
            if (windowsAsset is null)
                return new UpdateOperationResult(false, false, "Update-Manifest enthält kein Windows-Paket.");

            if (!releaseAssets.TryGetValue(windowsAsset.Name, out var packageUrl))
            {
                if (string.IsNullOrEmpty(windowsAsset.Url) || !Uri.TryCreate(windowsAsset.Url, UriKind.Absolute, out _))
                    return new UpdateOperationResult(false, false, "Update-Paket ist im Release nicht vorhanden.");
                packageUrl = windowsAsset.Url;
            }
            var packageSignatureUrl = !string.IsNullOrEmpty(windowsAsset.SignatureUrl) &&
                                      Uri.TryCreate(windowsAsset.SignatureUrl, UriKind.Absolute, out _)
                ? windowsAsset.SignatureUrl
                : releaseAssets.TryGetValue(windowsAsset.Name + ManifestSignatureSuffix, out var sigUrl)
                    ? sigUrl
                    : packageUrl + ManifestSignatureSuffix;

            var versionDir = Path.Combine(UpdatesDirectory, SafeVersionDirectory(manifest.Version));
            Directory.CreateDirectory(versionDir);
            var packagePath = Path.Combine(versionDir, Path.GetFileName(windowsAsset.Name));
            await DownloadFileAsync(packageUrl, packagePath, cancellationToken).ConfigureAwait(false);
            var packageSignature = Encoding.UTF8.GetString(await DownloadBytesAsync(packageSignatureUrl, cancellationToken).ConfigureAwait(false));
            return InstallVerifiedPackage(packagePath, windowsAsset, packageSignature, manifest.Version);
        }
        catch (OperationCanceledException)
        {
            return new UpdateOperationResult(false, false, "Update-Prüfung abgebrochen.");
        }
        catch (Exception error) when (error is HttpRequestException or IOException or UnauthorizedAccessException or TaskCanceledException or JsonException or DllNotFoundException or InvalidOperationException)
        {
            return new UpdateOperationResult(false, false, $"Update-Prüfung fehlgeschlagen: {error.Message}");
        }
    }

    /// <summary>
    /// Installs an update from offline files (USB, network share). The selected
    /// file is either `ecosys-update.json` (with sibling `.sig` and package/sig
    /// files) or the update `.zip` itself (with sibling `.sig` and manifest).
    /// </summary>
    public static UpdateOperationResult InstallFromOfflineFile(string selectedPath, string currentVersion)
    {
        try
        {
            if (string.IsNullOrWhiteSpace(selectedPath) || !File.Exists(selectedPath))
                return new UpdateOperationResult(false, false, "Die ausgewählte Update-Datei wurde nicht gefunden.");
            var directory = Path.GetDirectoryName(selectedPath) ?? ".";
            var manifestPath = selectedPath.EndsWith(".json", StringComparison.OrdinalIgnoreCase)
                ? selectedPath
                : Path.Combine(directory, ManifestAssetName);
            if (!File.Exists(manifestPath))
                return new UpdateOperationResult(false, false, "Update-Manifest (ecosys-update.json) fehlt im ausgewählten Ordner.");
            var manifestSignaturePath = manifestPath + ManifestSignatureSuffix;
            if (!File.Exists(manifestSignaturePath))
                return new UpdateOperationResult(false, false, "Signatur des Update-Manifests (.sig) fehlt.");

            var manifestBytes = File.ReadAllBytes(manifestPath);
            var manifestSignature = File.ReadAllText(manifestSignaturePath);
            if (!NativeNoise.VerifyProjectSignature(manifestBytes, manifestSignature))
                return new UpdateOperationResult(false, false, "Update-Manifest hat eine ungültige Signatur. Installation abgelehnt.");
            if (!TryParseManifest(manifestBytes, out var manifest, out var parseError) || manifest is null)
                return new UpdateOperationResult(false, false, parseError ?? "Update-Manifest ist ungültig.");
            if (!string.Equals(manifest.Platform, "windows", StringComparison.Ordinal))
                return new UpdateOperationResult(false, false, "Update-Manifest gilt nicht für Windows.");
            if (!IsNewerVersion(manifest.Version, currentVersion))
                return new UpdateOperationResult(false, false, $"Die Datei enthält Version {manifest.Version}; installiert ist bereits {currentVersion}.");

            FileInfo? packageFile = null;
            OfflineAsset? asset = null;
            if (selectedPath.EndsWith(".zip", StringComparison.OrdinalIgnoreCase))
            {
                packageFile = new FileInfo(selectedPath);
                asset = manifest.Assets.FirstOrDefault(item =>
                    string.Equals(item.Name, packageFile.Name, StringComparison.OrdinalIgnoreCase));
                if (asset is null)
                    return new UpdateOperationResult(false, false, "Die ausgewählte ZIP-Datei ist nicht im signierten Manifest aufgeführt.");
            }
            else
            {
                asset = manifest.Assets.FirstOrDefault(item => item.Name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase));
                if (asset is null)
                    return new UpdateOperationResult(false, false, "Update-Manifest enthält kein Windows-Paket.");
                var candidate = Path.Combine(directory, asset.Name);
                if (!File.Exists(candidate))
                    return new UpdateOperationResult(false, false, $"Update-Paket {asset.Name} fehlt im Ordner.");
                packageFile = new FileInfo(candidate);
            }

            var signaturePath = packageFile.FullName + ManifestSignatureSuffix;
            if (!File.Exists(signaturePath))
                return new UpdateOperationResult(false, false, "Signatur des Update-Pakets (.sig) fehlt. Installation abgelehnt.");
            string packageSignature;
            using (var reader = new StreamReader(signaturePath, Encoding.UTF8))
                packageSignature = reader.ReadToEnd();
            return InstallVerifiedPackage(packageFile.FullName, asset, packageSignature, manifest.Version);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or DllNotFoundException)
        {
            return new UpdateOperationResult(false, false, $"Offline-Update fehlgeschlagen: {error.Message}");
        }
    }

    private static UpdateOperationResult InstallVerifiedPackage(string packagePath, OfflineAsset asset, string signatureText, string version)
    {
        if (!PeerSigningKeys.IsHex(asset.Sha256, 32))
            return new UpdateOperationResult(false, false, "Update-Manifest enthält keine gültige SHA-256-Prüfsumme.");
        var packageBytes = File.ReadAllBytes(packagePath);
        if (asset.Size > 0 && (ulong)packageBytes.LongLength != asset.Size)
            return new UpdateOperationResult(false, false, "Update-Paket hat eine unerwartete Größe. Installation abgelehnt.");
        var actualHash = Convert.ToHexString(SHA256.HashData(packageBytes)).ToLowerInvariant();
        if (!string.Equals(actualHash, asset.Sha256, StringComparison.Ordinal))
            return new UpdateOperationResult(false, false, "SHA-256 des Update-Pakets weicht ab – beschädigt oder manipuliert. Installation abgelehnt.");
        if (!NativeNoise.VerifyProjectSignature(packageBytes, signatureText))
            return new UpdateOperationResult(false, false, "Update-Paket hat eine ungültige Signatur. Installation abgelehnt.");

        var versionDir = Path.Combine(UpdatesDirectory, Guid.NewGuid().ToString("N"));
        var staging = Path.Combine(versionDir, "staging");
        try
        {
            Directory.CreateDirectory(staging);
            ZipFile.ExtractToDirectory(packagePath, staging, overwriteFiles: true);
            if (!File.Exists(Path.Combine(staging, "Ecosys.Windows.exe")))
                return new UpdateOperationResult(false, false, "Update-Paket enthält Ecosys.Windows.exe nicht. Installation abgelehnt.");
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            return new UpdateOperationResult(false, false, $"Update-Paket konnte nicht entpackt werden: {error.Message}");
        }

        var executable = Environment.ProcessPath;
        if (string.IsNullOrEmpty(executable) || !File.Exists(executable))
            return new UpdateOperationResult(false, false, "Update wurde geprüft, aber der Programmstart für die Installation ist nicht verfügbar.");
        var appDirectory = AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar);
        try
        {
            var startInfo = new ProcessStartInfo
            {
                FileName = executable,
                Arguments = $"--apply-update \"{staging}\" \"{appDirectory}\" {Environment.ProcessId}",
                UseShellExecute = false,
                CreateNoWindow = true
            };
            Process.Start(startInfo);
            return new UpdateOperationResult(
                true,
                true,
                $"Update auf Version {version} wird nach dem Beenden installiert.",
                version);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception)
        {
            return new UpdateOperationResult(false, false, $"Update-Helfer konnte nicht gestartet werden: {error.Message}");
        }
    }

    /// <summary>
    /// Helper mode: waits for the old process to exit, copies the verified
    /// staging directory over the app directory and restarts Ecosys.
    /// </summary>
    public static int ApplyStagedUpdate(string stagingDirectory, string appDirectory, int parentProcessId)
    {
        var logPath = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Ecosys", "update.log");
        void Log(string message)
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(logPath)!);
                File.AppendAllText(logPath, $"[{DateTime.Now:O}] {message}{Environment.NewLine}");
            }
            catch { }
        }

        try
        {
            Log($"apply-update start: staging={stagingDirectory} app={appDirectory} pid={parentProcessId}");
            if (!Directory.Exists(stagingDirectory) || !File.Exists(Path.Combine(stagingDirectory, "Ecosys.Windows.exe")))
                return 2;
            try
            {
                using var parent = Process.GetProcessById(parentProcessId);
                if (!parent.HasExited)
                    parent.WaitForExit(60_000);
            }
            catch (ArgumentException)
            {
                // Parent already exited.
            }
            Directory.CreateDirectory(appDirectory);
            foreach (var source in Directory.EnumerateFiles(stagingDirectory, "*", SearchOption.AllDirectories))
            {
                var relative = Path.GetRelativePath(stagingDirectory, source);
                var destination = Path.Combine(appDirectory, relative);
                Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
                File.Copy(source, destination, overwrite: true);
            }
            Log("apply-update copied files");
            Process.Start(new ProcessStartInfo
            {
                FileName = Path.Combine(appDirectory, "Ecosys.Windows.exe"),
                WorkingDirectory = appDirectory,
                UseShellExecute = false
            });
            return 0;
        }
        catch (Exception error)
        {
            Log($"apply-update failed: {error}");
            return 1;
        }
    }

    private static async Task<byte[]> DownloadBytesAsync(string url, CancellationToken cancellationToken)
    {
        using var response = await Http.GetAsync(url, cancellationToken).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
        return await response.Content.ReadAsByteArrayAsync(cancellationToken).ConfigureAwait(false);
    }

    private static async Task DownloadFileAsync(string url, string destination, CancellationToken cancellationToken)
    {
        using var response = await Http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancellationToken).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
        await using var source = await response.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false);
        await using var target = new FileStream(destination, FileMode.Create, FileAccess.Write, FileShare.None, 81920, useAsync: true);
        await source.CopyToAsync(target, cancellationToken).ConfigureAwait(false);
    }

    private static bool TryParseManifest(byte[] bytes, out UpdateManifest? manifest, out string? error)
    {
        manifest = null;
        error = null;
        try
        {
            using var document = JsonDocument.Parse(bytes);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                error = "Update-Manifest ist kein JSON-Objekt.";
                return false;
            }
            var format = Text(root, "format");
            var version = Text(root, "version");
            var platform = Text(root, "platform");
            if (!string.Equals(format, "ecosys-update/1", StringComparison.Ordinal) ||
                string.IsNullOrWhiteSpace(version) || string.IsNullOrWhiteSpace(platform))
            {
                error = "Update-Manifest hat ein unbekanntes Format.";
                return false;
            }
            if (!root.TryGetProperty("assets", out var assets) || assets.ValueKind != JsonValueKind.Array)
            {
                error = "Update-Manifest enthält keine Dateiliste.";
                return false;
            }
            var list = new List<OfflineAsset>();
            foreach (var entry in assets.EnumerateArray())
            {
                if (entry.ValueKind != JsonValueKind.Object) continue;
                var name = Text(entry, "name");
                var sha256 = Text(entry, "sha256");
                if (string.IsNullOrEmpty(name) || string.IsNullOrEmpty(sha256) || name.Contains('/') || name.Contains('\\') || name.Contains(".."))
                {
                    error = "Update-Manifest enthält einen ungültigen Dateieintrag.";
                    return false;
                }
                ulong size = 0;
                if (entry.TryGetProperty("size", out var sizeElement) && sizeElement.TryGetUInt64(out var parsedSize))
                    size = parsedSize;
                list.Add(new OfflineAsset(
                    name,
                    sha256.ToLowerInvariant(),
                    size,
                    Text(entry, "url"),
                    Text(entry, "signatureUrl")));
            }
            manifest = new UpdateManifest(version, platform, list);
            return true;
        }
        catch (JsonException)
        {
            error = "Update-Manifest ist kein gültiges JSON.";
            return false;
        }
    }

    private static string? Text(JsonElement root, string name) =>
        root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString()
            : null;

    public static bool IsNewerVersion(string candidate, string current)
    {
        var left = ParseVersion(candidate);
        var right = ParseVersion(current);
        var count = Math.Max(left.Length, right.Length);
        for (var index = 0; index < count; index++)
        {
            var a = index < left.Length ? left[index] : 0;
            var b = index < right.Length ? right[index] : 0;
            if (a != b)
                return a > b;
        }
        return false;
    }

    private static int[] ParseVersion(string value)
    {
        var trimmed = value.Trim().TrimStart('v', 'V');
        var separator = trimmed.IndexOfAny(['-', '+']);
        if (separator >= 0)
            trimmed = trimmed[..separator];
        return trimmed.Split('.').Select(part => int.TryParse(part, out var number) ? number : 0).ToArray();
    }

    private static string SafeVersionDirectory(string version)
    {
        var safe = new string(version.Where(c => char.IsLetterOrDigit(c) || c is '.' or '-' or '_').ToArray());
        return string.IsNullOrEmpty(safe) ? Guid.NewGuid().ToString("N") : safe;
    }

    private sealed record UpdateManifest(string Version, string Platform, List<OfflineAsset> Assets);
    private sealed record OfflineAsset(string Name, string Sha256, ulong Size, string? Url, string? SignatureUrl);
}
