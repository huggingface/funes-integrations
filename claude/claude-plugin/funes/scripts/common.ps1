# Finding and running funes, listing Claude Code's transcripts, and the records kept beside this
# script. Dot-sourced, the script only defines its functions.

$FunesRecords = $PSScriptRoot

# The `converted` mark: every transcript written before its time is converted. A run stamps
# `converted.<pid>` before it reads a transcript, and its stamp becomes the mark only when every
# conversion went through. A transcript newer than the stamp, as one written while the run reads, is
# read again by a later run.
$FunesMark = Join-Path $FunesRecords 'converted'

# The user's home, as Claude Code finds it.
function Get-FunesHome {
    if ($env:USERPROFILE) { return $env:USERPROFILE }
    return [Environment]::GetFolderPath('UserProfile')
}

# A record's text, trimmed, or '' when there is none.
function Get-FunesRecord([string]$name) {
    $path = Join-Path $FunesRecords $name
    try { if ([IO.File]::Exists($path)) { return ([IO.File]::ReadAllText($path)).Trim() } } catch {}
    return ''
}

function Set-FunesRecord([string]$name, [string]$value) {
    [IO.File]::WriteAllText((Join-Path $FunesRecords $name), "$value`n", [System.Text.UTF8Encoding]::new($false))
}

# funes as a program to start, or $null: `$name` when it is a path, else `$name` in the absolute
# entries of PATH, then in ~\.local\bin, where funes's installer puts it. A hook can run with a
# minimal PATH (launched from an IDE), and a relative entry would be read against the directory the
# agent works in.
function Find-Funes([string]$name) {
    if ($name -match '[\\/]') {
        if ([IO.File]::Exists($name)) { return $name }
        return $null
    }
    if (-not [IO.Path]::HasExtension($name)) { $name += '.exe' }
    foreach ($dir in ($env:PATH -split ';')) {
        $dir = $dir.Trim().Trim('"')
        if ($dir -notmatch '^([A-Za-z]:[\\/]|\\\\)') { continue }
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

# Run funes at `$exe` with `$arguments` and an empty standard input (given a terminal, funes asks
# and waits), its output read as the UTF-8 it writes. Returns its exit status (`Code`), standard
# output (`Out`) and standard error (`Err`). Throws when it does not start.
function Invoke-FunesProcess([string]$exe, [string[]]$arguments) {
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $info = [System.Diagnostics.ProcessStartInfo]::new($exe)
    $info.Arguments = [string]::Join(' ', @($arguments | ForEach-Object { ConvertTo-FunesArgument $_ }))
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $utf8
    $info.StandardErrorEncoding = $utf8
    $process = [System.Diagnostics.Process]::Start($info)
    $process.StandardInput.Close()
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

# Where Claude Code keeps its transcripts: under its config directory, which `CLAUDE_CONFIG_DIR`
# moves.
function Get-ClaudeProjects {
    $config = $env:CLAUDE_CONFIG_DIR
    if (-not $config) { $config = Join-Path (Get-FunesHome) '.claude' }
    return Join-Path $config 'projects'
}

# The transcripts under `$projects`, written after `$since` when it is given. A sub-agent's
# transcript nests under its session's directory. The journal a workflow keeps beside its
# sub-agents holds no turn and is left out.
function Get-ClaudeTranscripts([string]$projects, $since) {
    $keep = { param($name) $name.EndsWith('.jsonl', [StringComparison]::Ordinal) -and $name -cne 'journal.jsonl' }
    return , (Get-FunesFiles $projects $keep $since)
}

# An empty file dated `$age` minutes back.
function New-FunesStamp([string]$path, [int]$age = 0) {
    [IO.File]::WriteAllBytes($path, [byte[]]@())
    [IO.File]::SetLastWriteTimeUtc($path, [DateTime]::UtcNow.AddMinutes(-$age))
}

function Remove-FunesFile([string]$path) {
    try { if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) } } catch {}
}

# `$from` into the place of `$to` in one step: a run never finds `$to` missing.
function Move-FunesFile([string]$from, [string]$to) {
    try {
        if ([IO.File]::Exists($to)) { [IO.File]::Replace($from, $to, [NullString]::Value) } else { [IO.File]::Move($from, $to) }
    } catch {}
}
