using System.Reflection;
using System.Text.Json;
using Ecosys.Windows.Security;

namespace Ecosys.Windows.Update;

/// <summary>
/// Official build attestation (`ecosys-build.json`). The release workflow signs
/// platform, version and artifact hash with the project key; the embedded public
/// key lives in the Rust core and is checked through <see cref="NativeNoise"/>.
/// A missing or invalid attestation means this is an unofficial build.
/// </summary>
public sealed record BuildAttestation(
    bool IsOfficial,
    string Version,
    string Platform,
    string ArtifactSha256,
    string Signature,
    string Reason)
{
    public const string Format = "ecosys-build/1";

    public static BuildAttestation Load()
    {
        var currentVersion = CurrentVersion();
        try
        {
            var bytes = ReadAttestationBytes();
            if (bytes is null)
                return new BuildAttestation(false, currentVersion, "windows", "", "", "Kein signierter Build-Ausweis gefunden (inoffizieller Build).");

            using var document = JsonDocument.Parse(bytes);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
                return Unofficial(currentVersion, "Build-Ausweis ist ungültig.");

            var format = Text(root, "format");
            var platform = Text(root, "platform");
            var version = Text(root, "version");
            var artifact = Text(root, "artifactSha256") ?? "";
            var signature = Text(root, "signature") ?? "";
            if (!string.Equals(format, Format, StringComparison.Ordinal))
                return Unofficial(currentVersion, "Build-Ausweis hat ein unbekanntes Format.");
            if (platform is null || !string.Equals(platform, "windows", StringComparison.Ordinal))
                return Unofficial(currentVersion, "Build-Ausweis gilt nicht für Windows.");
            if (string.IsNullOrWhiteSpace(version) || version.Length > 32)
                return Unofficial(currentVersion, "Build-Ausweis enthält keine gültige Version.");
            if (!NativeNoise.VerifyOfficialClaim(platform, version, artifact, signature))
                return Unofficial(currentVersion, "Build-Signatur ungültig – dieser Build ist nicht offiziell signiert.");

            return new BuildAttestation(true, version, platform, artifact, signature, "Offizieller, projekt-signierter Build.");
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or DllNotFoundException or InvalidOperationException)
        {
            return Unofficial(currentVersion, $"Build-Ausweis nicht prüfbar: {error.Message}");
        }
    }

    private static BuildAttestation Unofficial(string version, string reason) =>
        new(false, version, "windows", "", "", reason);

    private static byte[]? ReadAttestationBytes()
    {
        var assembly = Assembly.GetExecutingAssembly();
        using var stream = assembly.GetManifestResourceStream("Ecosys.Windows.Assets.ecosys-build.json");
        if (stream is not null)
        {
            using var memory = new MemoryStream();
            stream.CopyTo(memory);
            return memory.ToArray();
        }

        var path = Path.Combine(AppContext.BaseDirectory, "ecosys-build.json");
        return File.Exists(path) ? File.ReadAllBytes(path) : null;
    }

    private static string? Text(JsonElement root, string name) =>
        root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString()
            : null;

    public static string CurrentVersion()
    {
        var version = Assembly.GetExecutingAssembly().GetName().Version;
        return version is null ? "0.1.0" : $"{version.Major}.{version.Minor}.{Math.Max(0, version.Build)}";
    }
}
