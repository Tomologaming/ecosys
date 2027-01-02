using System.Text.Json;

namespace Ecosys.Windows.Update;

/// <summary>
/// Persisted update and client-integrity preferences. A missing or damaged file
/// falls back to automatic updates enabled and strict official-client mode off.
/// </summary>
public sealed class UpdateSettings
{
    private readonly string? path;

    public bool AutomaticUpdates { get; set; } = true;
    public bool RequireOfficialClients { get; set; }

    public UpdateSettings(string? path = null) => this.path = path;

    public static string DefaultPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Ecosys",
        "update-settings.json");

    public static UpdateSettings Load(string? path = null)
    {
        var target = path ?? DefaultPath;
        var settings = new UpdateSettings(target);
        try
        {
            if (!File.Exists(target))
                return settings;
            using var document = JsonDocument.Parse(File.ReadAllText(target));
            var root = document.RootElement;
            if (root.ValueKind == JsonValueKind.Object)
            {
                if (root.TryGetProperty("automaticUpdates", out var automatic) &&
                    automatic.ValueKind is JsonValueKind.True or JsonValueKind.False)
                    settings.AutomaticUpdates = automatic.GetBoolean();
                if (root.TryGetProperty("requireOfficialClients", out var strict) &&
                    strict.ValueKind is JsonValueKind.True or JsonValueKind.False)
                    settings.RequireOfficialClients = strict.GetBoolean();
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            // Fail to safe defaults; corrupt preferences never crash the app.
        }
        return settings;
    }

    public bool Save()
    {
        if (path is null)
            return false;
        string? temporary = null;
        try
        {
            var directory = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(directory))
                Directory.CreateDirectory(directory);
            temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
            File.WriteAllText(temporary, JsonSerializer.Serialize(new
            {
                automaticUpdates = AutomaticUpdates,
                requireOfficialClients = RequireOfficialClients
            }));
            File.Move(temporary, path, overwrite: true);
            temporary = null;
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return false;
        }
        finally
        {
            if (temporary is not null)
            {
                try { if (File.Exists(temporary)) File.Delete(temporary); }
                catch { }
            }
        }
    }
}
