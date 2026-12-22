using System;
using System.IO;
using System.Reflection;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Windows.Forms;

internal static class BatteryLimit
{
    private static string ReadScript(string name)
    {
        using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
        using (var reader = new StreamReader(stream))
            return reader.ReadToEnd();
    }

    [STAThread]
    private static int Main(string[] args)
    {
        bool test = args.Length == 1 && args[0] == "--self-test";
        try
        {
            if (!test && args.Length != 0)
                throw new ArgumentException("Start BatteryLimit.exe without arguments to open the tray.");
            using (var runspace = RunspaceFactory.CreateRunspace())
            using (var ps = PowerShell.Create())
            {
                runspace.ApartmentState = System.Threading.ApartmentState.STA;
                runspace.ThreadOptions = PSThreadOptions.UseCurrentThread;
                runspace.Open();
                ps.Runspace = runspace;
                string core = ReadScript("Core.ps1");
                runspace.SessionStateProxy.SetVariable("EmbeddedCore", core);
                runspace.SessionStateProxy.SetVariable("Mode", "tray");
                string entry = test ? @"
                    $worker=[PowerShell]::Create()
                    try {
                        Initialize-TrayWorker $worker
                        $worker.Commands.Clear()
                        $ok=$worker.AddScript('Get-Wanted @{limit=$true;travelUntil=0} 1').Invoke()
                        if ($worker.HadErrors -or !$ok[0]) { throw 'Worker failed' }
                        if (!(Get-Command Start-Tray) -or !$DataDir) { throw 'Tray failed' }
                    } finally { $worker.Dispose() }
                " : @"
                    $null=[IO.Directory]::CreateDirectory($DataDir)
                    Start-Tray
                ";
                ps.AddScript(core + "\n" + ReadScript("Tray.ps1") + "\n" + entry);
                ps.Invoke();
                if (ps.HadErrors) throw new Exception(ps.Streams.Error[0].ToString());
            }
            return 0;
        }
        catch (Exception error)
        {
            if (test) Console.Error.WriteLine(error.ToString());
            else MessageBox.Show(error.Message, "BatteryLimit", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
