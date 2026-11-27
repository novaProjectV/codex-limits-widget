using System;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("Codex Limits Widget")]
[assembly: AssemblyDescription("Windows desktop widget for OpenAI Codex usage limits")]
[assembly: AssemblyProduct("Codex Limits Widget")]
[assembly: AssemblyVersion("1.0.1.0")]
[assembly: AssemblyFileVersion("1.0.1.0")]

internal static class WidgetLauncher
{
    [STAThread]
    private static int Main(string[] args)
    {
        bool check = Array.IndexOf(args, "--check") >= 0;
        try
        {
            string codexExe = null;
            for (int index = 0; index < args.Length; index++)
            {
                if (args[index] == "--check")
                    continue;

                if (args[index] != "--codex-exe" || index + 1 >= args.Length)
                    throw new ArgumentException("Usage: CodexLimitsWidget.exe [--check] [--codex-exe <path>]");

                codexExe = args[++index];
            }

            using (Stream resource = typeof(WidgetLauncher).Assembly.GetManifestResourceStream("CodexLimitsWidget.ps1"))
            using (var reader = new StreamReader(resource))
            using (Runspace runspace = RunspaceFactory.CreateRunspace())
            using (PowerShell shell = PowerShell.Create())
            {
                runspace.ApartmentState = ApartmentState.STA;
                runspace.ThreadOptions = PSThreadOptions.UseCurrentThread;
                runspace.Open();
                shell.Runspace = runspace;
                shell.AddScript(reader.ReadToEnd());
                if (check)
                    shell.AddParameter("Check");
                if (!String.IsNullOrEmpty(codexExe))
                    shell.AddParameter("CodexExe", codexExe);
                if (check)
                    shell.AddCommand("ConvertTo-Json").AddParameter("Depth", 5);

                foreach (PSObject result in shell.Invoke())
                    if (check)
                        Console.WriteLine(result);

                if (shell.HadErrors)
                    throw new InvalidOperationException(shell.Streams.Error[0].ToString());
            }

            return 0;
        }
        catch (Exception exception)
        {
            string message = exception.GetBaseException().Message;
            if (check)
                Console.Error.WriteLine(message);
            else
                MessageBox.Show(message, "Codex Limits Widget", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
