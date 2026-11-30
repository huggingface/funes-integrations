# Finding and running funes, listing Codex's rollouts, the records kept beside this script, and the
# plugin's data directory. Dot-sourced, the script only defines its functions.

$FunesRecords = $PSScriptRoot

# The user's home, as Codex finds it.
function Get-FunesHome {
    if ($env:USERPROFILE) { return $env:USERPROFILE }
    return [Environment]::GetFolderPath('UserProfile')
}

# Codex's home: `CODEX_HOME`, else .codex under the user's home.
function Get-CodexHome {
    if ($env:CODEX_HOME) { return $env:CODEX_HOME }
    return Join-Path (Get-FunesHome) '.codex'
}

# Where Codex keeps the plugin's data, `<plugin>-<marketplace>` under its home. What the hooks write
# (their log, the `converted` mark, the `pushed` stamp) and the memory's rows go there, never into
# the plugin: trusting the hooks pins a hash of the whole plugin, checked before each run, so a file
# written into it voids the trust at the first turn. Codex names the directory to a hook as
# PLUGIN_DATA, which is not read here: outside this plugin's hooks it names another plugin's.
function Get-CodexData { return Join-Path (Get-CodexHome) 'plugins\data\funes-huggingface' }

# The `converted` mark: every rollout written before its time is converted. A run stamps
# `converted.<pid>` before it reads a rollout, and its stamp becomes the mark only when every
# conversion went through. A rollout written while the run reads is newer than the stamp, so the
# next run converts it.
$FunesMark = Join-Path (Get-CodexData) 'converted'

# A record's text, trimmed, or '' when there is none.
function Get-FunesRecord([string]$name) {
    $path = Join-Path $FunesRecords $name
    try { if ([IO.File]::Exists($path)) { return ([IO.File]::ReadAllText($path)).Trim() } } catch {}
    return ''
}

function Set-FunesRecord([string]$name, [string]$value) {
    [IO.File]::WriteAllText((Join-Path $FunesRecords $name), "$value`n", [System.Text.UTF8Encoding]::new($false))
}

# Whether a path names the same place from every directory: a drive and a root (C:\x), or a share
# (\\server\x). `\x` and `C:x` depend on the current drive and its directory.
function Test-FunesFullPath([string]$path) { return $path -match '^([A-Za-z]:[\\/]|[\\/]{2})' }

# funes as a program to start, or $null: `$name` when it is a path, else `$name` in the absolute
# entries of PATH, then in ~\.local\bin, where funes's installer puts it. A hook can run with a
# minimal PATH (launched from an IDE), and a relative entry would be read against the directory the
# agent works in.
function Find-Funes([string]$name) {
    if ($name -match '[\\/]') {
        try { $exe = [IO.Path]::GetFullPath($name) } catch { return $null }
        if ([IO.File]::Exists($exe)) { return $exe }
        return $null
    }
    if (-not [IO.Path]::HasExtension($name)) { $name += '.exe' }
    foreach ($dir in ($env:PATH -split ';')) {
        $dir = $dir.Trim().Trim('"')
        if (-not (Test-FunesFullPath $dir)) { continue }
        try { $exe = [IO.Path]::Combine($dir, $name) } catch { continue }
        if ([IO.File]::Exists($exe)) { return $exe }
    }
    $exe = [IO.Path]::Combine((Get-FunesHome), '.local', 'bin', $name)
    if ([IO.File]::Exists($exe)) { return $exe }
    return $null
}

# An argument as a Windows program reads it back from its command line.
function ConvertTo-FunesArgument([string]$a) {
    if ($a -and $a -notmatch '[\s"]') { return $a }
    return '"' + ($a -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

# Run funes at `$exe` with `$arguments`, its output read as the UTF-8 it writes. Returns its exit
# status (`Code`), standard output (`Out`) and standard error (`Err`). Throws when it does not start.
function Invoke-FunesProcess([string]$exe, [string[]]$arguments) {
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $info = [System.Diagnostics.ProcessStartInfo]::new($exe)
    $info.Arguments = [string]::Join(' ', @($arguments | ForEach-Object { ConvertTo-FunesArgument $_ }))
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $utf8
    $info.StandardErrorEncoding = $utf8
    $process = [System.Diagnostics.Process]::Start($info)
    $stderr = $process.StandardError.ReadToEndAsync()
    $stdout = $process.StandardOutput.ReadToEnd()
    $process.WaitForExit()
    return [pscustomobject]@{ Code = $process.ExitCode; Out = $stdout; Err = $stderr.Result }
}

# The files under `$root` whose name `$keep` accepts, written after `$since` when it is given. A
# directory link is not followed.
function Get-FunesFiles([string]$root, [scriptblock]$keep, $since) {
    $found = [System.Collections.Generic.List[string]]::new()
    $dirs = [System.Collections.Generic.Stack[System.IO.DirectoryInfo]]::new()
    $dirs.Push([System.IO.DirectoryInfo]::new($root))
    while ($dirs.Count) {
        $dir = $dirs.Pop()
        try { $entries = $dir.GetFileSystemInfos() } catch { continue }
        foreach ($entry in $entries) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($entry -is [System.IO.DirectoryInfo]) { $dirs.Push($entry); continue }
            if (-not (& $keep $entry.Name)) { continue }
            if ($null -ne $since -and $entry.LastWriteTimeUtc -le $since) { continue }
            $found.Add($entry.FullName)
        }
    }
    return , $found
}

# Where Codex keeps its rollouts.
function Get-CodexSessions { return Join-Path (Get-CodexHome) 'sessions' }

# The rollouts under `$sessions`, written after `$since` when it is given.
function Get-CodexRollouts([string]$sessions, $since) {
    $keep = { param($name) $name.StartsWith('rollout-', [StringComparison]::Ordinal) -and $name.EndsWith('.jsonl', [StringComparison]::Ordinal) }
    return , (Get-FunesFiles $sessions $keep $since)
}

# An empty file, stamped now.
function New-FunesStamp([string]$path) {
    [IO.File]::WriteAllBytes($path, [byte[]]@())
    [IO.File]::SetLastWriteTimeUtc($path, [DateTime]::UtcNow)
}

function Remove-FunesFile([string]$path) {
    try { if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) } } catch {}
}

function Move-FunesFile([string]$from, [string]$to) {
    try {
        if ([IO.File]::Exists($to)) { [IO.File]::Delete($to) }
        [IO.File]::Move($from, $to)
    } catch {}
}
