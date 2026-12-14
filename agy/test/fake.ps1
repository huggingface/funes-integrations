# Stand-ins for the programs setup.ps1 and the hooks start: New-FunesFake compiles one executable,
# with the C# compiler of the .NET Framework every Windows has, and copies it under each name it is
# given. Windows runs no script by its first line, so the stand-ins are programs. What one does goes
# by its name:
#
#   funes  with FUNES_TEST_VERSION set, `funes --version` prints `funes <FUNES_TEST_VERSION>`.
#          With FUNES_TEST_PAGES set, `funes sessions --memory local ... --offset N` prints the file
#          N there. Otherwise it appends `<HF_HUB_USER_AGENT_ORIGIN>: <arguments>` to
#          FUNES_TEST_CLI_LOG, with ` (stdin is a terminal)` after them when it is one, writes the
#          directory it runs in to `<log>.cwd`, and an index exits 75, as funes does when the
#          memory is busy, while `<log>.busy` exists
#   agy    `agy --version` prints a version. Otherwise it appends its arguments to
#          FUNES_TEST_CLI_LOG, and, as agy does, removing an MCP server it does not hold fails,
#          while uninstalling a plugin it does not hold succeeds
#   other  appends its arguments to FUNES_TEST_CLI_LOG

$FunesFakeSource = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading;

public static class FunesFake {
    static void Append(string path, string text) {
        // Stand-ins side by side share the log.
        for (int attempt = 0; ; attempt++) {
            try {
                using (var log = new FileStream(path, FileMode.Append, FileAccess.Write, FileShare.Read)) {
                    var bytes = new UTF8Encoding(false).GetBytes(text);
                    log.Write(bytes, 0, bytes.Length);
                }
                return;
            } catch (IOException) {
                if (attempt > 200) throw;
                Thread.Sleep(10);
            }
        }
    }

    public static int Main(string[] args) {
        string name = Path.GetFileNameWithoutExtension(Process.GetCurrentProcess().MainModule.FileName);
        string log = Environment.GetEnvironmentVariable("FUNES_TEST_CLI_LOG");
        string line = string.Join(" ", args);
        if (name == "funes") {
            string version = Environment.GetEnvironmentVariable("FUNES_TEST_VERSION");
            if (!string.IsNullOrEmpty(version) && line == "--version") {
                Console.WriteLine("funes " + version);
                return 0;
            }
            string pages = Environment.GetEnvironmentVariable("FUNES_TEST_PAGES");
            if (!string.IsNullOrEmpty(pages)) {
                if (args.Length < 3 || args[0] != "sessions" || args[1] != "--memory" || args[2] != "local") return 1;
                string offset = "0";
                for (int i = 0; i + 1 < args.Length; i++) if (args[i] == "--offset") offset = args[i + 1];
                byte[] page = File.ReadAllBytes(Path.Combine(pages, offset));
                using (var stdout = Console.OpenStandardOutput()) stdout.Write(page, 0, page.Length);
                return 0;
            }
            string terminal = Console.IsInputRedirected ? "" : " (stdin is a terminal)";
            if (log != null) Append(log, (Environment.GetEnvironmentVariable("HF_HUB_USER_AGENT_ORIGIN") ?? "") + ": " + line + terminal + "\n");
            if (log != null) try { File.WriteAllText(log + ".cwd", Environment.CurrentDirectory); } catch (IOException) {}
            if (args.Length > 0 && args[0] == "index" && log != null && File.Exists(log + ".busy")) return 75;
            return 0;
        }
        if (name == "agy" && line == "--version") {
            Console.WriteLine("1.5.22");
            return 0;
        }
        if (log != null) Append(log, line + "\n");
        if (name == "agy" && args.Length >= 1 && args[0] == "plugin" && log != null) {
            if (File.Exists(log + ".no-plugin")) {
                Console.Error.WriteLine("Error: unknown command \"plugin\"");
                return 1;
            }
            if (args.Length >= 2 && args[1] == "install" && File.Exists(log + ".fail-install")) {
                Console.Error.WriteLine("Error: failed to copy plugin: Access is denied.");
                return 1;
            }
        }
        if (name == "agy" && args.Length >= 3 && args[0] == "mcp" && log != null) {
            if (args[1] == "add") File.WriteAllText(log + ".mcp", "");
            if (args[1] == "remove") {
                if (!File.Exists(log + ".mcp")) {
                    Console.Error.WriteLine("Error: MCP server \"" + args[2] + "\" not found");
                    return 1;
                }
                File.Delete(log + ".mcp");
            }
        }
        return 0;
    }
}
'@

function New-FunesFake([string]$dir, [string[]]$names) {
    [void][IO.Directory]::CreateDirectory($dir)
    $exe = Join-Path $dir "$($names[0]).exe"
    Add-Type -TypeDefinition $FunesFakeSource -Language CSharp -OutputType ConsoleApplication -OutputAssembly $exe
    foreach ($name in $names | Select-Object -Skip 1) { Copy-Item -LiteralPath $exe -Destination (Join-Path $dir "$name.exe") -Force }
}

# A program run to its end, its output read as UTF-8: what it printed, and how it exited.
function Invoke-FunesTestProgram([string]$exe, [string[]]$arguments, [string]$stdin) {
    $info = [System.Diagnostics.ProcessStartInfo]::new($exe)
    $info.Arguments = [string]::Join(' ', @($arguments | ForEach-Object { if ($_ -match '[\s"]' -or -not $_) { '"' + $_ + '"' } else { $_ } }))
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $info.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
    $process = [System.Diagnostics.Process]::Start($info)
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    if ($stdin) {
        $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($stdin)
        $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    }
    $process.StandardInput.Close()
    $process.WaitForExit()
    return [pscustomobject]@{ Code = $process.ExitCode; Out = $stdout.Result + $stderr.Result }
}

# A script run as funes runs a setup, and an agent its hooks: by Windows PowerShell, from its file.
function Invoke-FunesTestScript([string]$script, [string[]]$arguments, [string]$stdin) {
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Invoke-FunesTestProgram $powershell (@('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $script) + $arguments) $stdin
}

# The PATH a test runs under: its stand-ins and Windows' own directories, where Windows PowerShell
# is, and nothing a developer installed.
function Get-FunesTestPath([string]$bin) {
    $system = Join-Path $env:SystemRoot 'System32'
    $paths = @($system, $env:SystemRoot, (Join-Path $system 'WindowsPowerShell\v1.0'))
    if ($bin) { $paths = @($bin) + $paths }
    return [string]::Join(';', $paths)
}
