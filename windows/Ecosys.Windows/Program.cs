using Ecosys.Windows.UI;

namespace Ecosys.Windows;

internal static class Program
{
    // WinForms common dialogs (OpenFileDialog) and the Windows clipboard require
    // a single-threaded apartment. Top-level statements compile to a Main
    // without [STAThread], which made every file picker open throw
    // ThreadStateException and end in the crash dialog.
    [STAThread]
    private static void Main(string[] args)
    {
        if (args.Length >= 4 && string.Equals(args[0], "--apply-update", StringComparison.Ordinal))
        {
            var exitCode = Update.UpdateService.ApplyStagedUpdate(
                args[1], args[2], int.TryParse(args[3], out var pid) ? pid : 0);
            Environment.Exit(exitCode);
        }

        ApplicationConfiguration.Initialize();

        Application.ThreadException += (_, args) => Report(args.Exception);

        AppDomain.CurrentDomain.UnhandledException += (_, args) =>
        {
            if (args.ExceptionObject is Exception exception)
                Report(exception);
        };

        Application.Run(new EcosysForm());
    }

    private static void Report(Exception exception)
    {
        try
        {
            var folder = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "Ecosys");
            Directory.CreateDirectory(folder);
            File.AppendAllText(
                Path.Combine(folder, "crash.log"),
                $"[{DateTime.Now:O}]{Environment.NewLine}{exception}{Environment.NewLine}{Environment.NewLine}");
        }
        catch
        {
            // Logging must never crash the app.
        }

        try
        {
            NoticeDialog.Show(
                null,
                "Ecosys",
                "Ecosys konnte nicht fortfahren",
                "Die Anwendung hat ein unerwartetes Problem festgestellt. Die technischen Details stehen in der Protokolldatei.",
                Describe(exception),
                NoticeKind.Error);
        }
        catch
        {
            MessageBox.Show(
                exception.Message,
                "Ecosys",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
        }
    }

    private static string Describe(Exception exception)
    {
        var topFrame = exception.StackTrace?
            .Split('\n', StringSplitOptions.RemoveEmptyEntries)
            .FirstOrDefault()?
            .Trim();
        var summary = $"{exception.GetType().Name}: {exception.Message}";
        return string.IsNullOrEmpty(topFrame) ? summary : $"{summary}{Environment.NewLine}{topFrame}";
    }
}
