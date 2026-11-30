# Codex's hooks. Stop indexes the turn just completed. With a memory bound, SessionStart and
# SessionEnd publish (`--publish`), and so does a turn once the last push is `$PushEvery` minutes
# old.
#
#   funes-index.ps1 [--publish]                       the hook: start the worker and return
#   funes-index.ps1 --worker <payload> [--publish]    the worker: convert, index, push
#
# No locking: `funes` serializes local-memory writes itself. A run that loses the lock exits
# non-zero, is logged, and the next turn re-sweeps the same content: indexing is idempotent.

$Here = $PSScriptRoot
$Harness = 'codex'
# How old the last push gets, in minutes, before a turn pushes too. A push compacts the remote once
# enough rows sit unindexed there, so many small pushes compact it more often than a few large ones.
$PushEvery = 60

. (Join-Path $Here 'common.ps1')

# The plugin's data directory, as Codex names it to this hook.
$Data = $env:PLUGIN_DATA
if (-not $Data) { $Data = Get-CodexData }
$FunesMark = Join-Path $Data 'converted'
$Log = Join-Path $Data 'funes-sync.log'
try { [void][IO.Directory]::CreateDirectory($Data) } catch {}

# One line into the log, appended whole: workers side by side share it.
function Write-FunesLog([string]$text) {
    $offset = [DateTimeOffset]::Now
    $line = $offset.ToString("yyyy-MM-dd'T'HH:mm:ss") + $offset.ToString('zzz').Replace(':', '') + ' ' + $text + "`n"
    Add-FunesLogText $line
}

function Add-FunesLogText([string]$text) {
    if (-not $text) { return }
    try {
        $stream = [System.IO.FileStream]::new($Log, [IO.FileMode]::Append, [Security.AccessControl.FileSystemRights]::AppendData,
            ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete), 4096, [IO.FileOptions]::None)
        try {
            $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($text)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally {
            $stream.Dispose()
        }
    } catch {}
}

# The funes `setup.ps1` recorded. A recorded path that is gone falls back to `funes` on PATH.
function Find-RecordedFunes {
    $name = Get-FunesRecord 'funes-bin'
    if (-not $name) { $name = 'funes' }
    $exe = Find-Funes $name
    if ($exe -or $name -notmatch '[\\/]') { return $exe }
    Write-FunesLog "funes pinned at $name is gone; looking for funes on PATH"
    return Find-Funes 'funes'
}

# Run funes with `$arguments`, its output into the log, and return its exit status.
function Invoke-Funes([string[]]$arguments) {
    try {
        $run = Invoke-FunesProcess $script:Funes $arguments
    } catch {
        Write-FunesLog "funes failed to start: $($_.Exception.Message)"
        return 127
    }
    Add-FunesLogText ($run.Out + $run.Err)
    return $run.Code
}

# The rollout the payload names. `transcript_path` is always a key and sometimes null (an ephemeral
# run writes no file at all), so fall back to the rollout whose name carries the session id. Codex
# suffixes a forked thread's file, hence the second pattern.
function Get-CodexNamed([string]$payload) {
    try { $hookEvent = ConvertFrom-FunesJson (Read-FunesText $payload) } catch { return '' }
    if (-not ($hookEvent -is $script:FunesDict)) { return '' }
    $path = $hookEvent['transcript_path']
    if ($path -is [string] -and $path -and [IO.File]::Exists($path)) { return $path }
    $sid = $hookEvent['session_id']
    if (-not ($sid -is [string]) -or -not $sid) { return '' }
    $keep = { param($name) $name.StartsWith('rollout-', [StringComparison]::Ordinal) -and ($name.EndsWith("-$sid.jsonl", [StringComparison]::Ordinal) -or ($name.Contains("-$($sid)_") -and $name.EndsWith('.jsonl', [StringComparison]::Ordinal))) }
    $found = Get-FunesFiles (Get-CodexSessions) $keep $null
    if ($found.Count) { return $found[0] }
    return ''
}

# Convert one rollout into the spool, under its file stem:
#   <sessions>\<yyyy>\<mm>\<dd>\rollout-<time>-<id>.jsonl  ->  <spool>\rollout-<time>-<id>.funes.jsonl
# Returns whether the conversion went through. A missing rollout has nothing to convert.
function Convert-CodexOne([string]$src) {
    if (-not [IO.File]::Exists($src)) { return $true }
    $stem = [IO.Path]::GetFileNameWithoutExtension($src)
    try {
        Convert-CodexRollout $src ([IO.Path]::Combine($script:Spool, "$stem.funes.jsonl"))
        Write-FunesLog "convert: $stem"
        return $true
    } catch {
        Add-FunesLogText ("convert: " + $_.Exception.Message + "`n")
        Write-FunesLog "convert: FAILED for $src"
        return $false
    }
}

# Whether two paths name the same file, as Windows compares them.
function Test-FunesSamePath([string]$a, [string]$b) {
    if (-not $a -or -not $b) { return $false }
    try { return [string]::Equals([IO.Path]::GetFullPath($a), [IO.Path]::GetFullPath($b), [StringComparison]::OrdinalIgnoreCase) } catch { return $false }
}

# Convert the rollouts written since the `converted` mark, but `$named`: the sessions whose hook
# never fired (untrusted, timed out, a host that died mid-turn). Before the first mark, the sweep
# starts from the `spool` record, which `setup.ps1 add` writes before it converts the history. A
# failed conversion drops `$stamp`.
function Convert-CodexStale([string]$named, [string]$stamp) {
    $sessions = Get-CodexSessions
    if (-not [IO.Directory]::Exists($sessions)) { return }
    $since = $FunesMark
    if (-not [IO.File]::Exists($since)) { $since = Join-Path $FunesRecords 'spool' }
    foreach ($src in (Get-CodexRollouts $sessions ([IO.File]::GetLastWriteTimeUtc($since)))) {
        if (Test-FunesSamePath $src $named) { continue }
        if (-not (Convert-CodexOne $src)) { Remove-FunesFile $stamp }
    }
}

# Name funes, this agent and its version (when known) in funes's Hub requests: hf-hub appends
# HF_HUB_USER_AGENT_ORIGIN to its User-Agent. An origin already set is kept in front.
function Set-FunesHubOrigin([string]$version) {
    $origin = "funes; agent/$Harness"
    if ($version) { $origin += "; agent_version/$version" }
    if ($env:HF_HUB_USER_AGENT_ORIGIN) { $origin = "$($env:HF_HUB_USER_AGENT_ORIGIN); $origin" }
    $env:HF_HUB_USER_AGENT_ORIGIN = $origin
}

# The Codex version that wrote a rollout, from the session_meta record that opens it.
function Get-CodexVersion([string]$src) {
    if (-not $src -or -not [IO.File]::Exists($src)) { return '' }
    try { $lines = (Read-FunesText $src).Split([char]10) } catch { return '' }
    foreach ($line in ($lines | Select-Object -First 5)) {
        try { $r = ConvertFrom-FunesJson ($line) } catch { continue }
        if ($r -is $script:FunesDict -and $r['type'] -ceq 'session_meta' -and $r['payload'] -is $script:FunesDict -and $r['payload']['cli_version'] -is [string]) {
            return $r['payload']['cli_version']
        }
    }
    return ''
}

# The memory this host is bound to, '' for the local memory. `setup.ps1 add` records it, and
# `funes bind` runs `setup.ps1 add` again.
function Get-FunesBoundMemory { return (Get-FunesRecord 'memory') -replace '\s', '' }

# Push what the local memory holds to the memory `$memory`. A first push to a memory this index
# shares no chunks with is refused off a terminal. funes does it once, interactively, when it binds
# the memory.
function Invoke-FunesPush([string]$memory) {
    Write-FunesLog "push: start ($memory)"
    $rc = Invoke-Funes @('push', $memory)
    if ($rc -eq 0) { Write-FunesLog 'push: ok' }
    elseif ($rc -eq 2) { Write-FunesLog 'push: WARN - secrets held back; run `funes scrub`, then it publishes next run' }
    else { Write-FunesLog "push: FAILED (exit $rc)" }
}

# A turn: index, then push to the bound memory once the last push is `$PushEvery` minutes old, as a
# session can end without SessionEnd firing (a window closed, a host disconnected).
# - No push after a failed index: it would miss this turn.
# - The `pushed` stamp is taken whatever the push's outcome, so a failed push waits too.
# - Two runs may both push: funes lets one through.
function Invoke-FunesTurn {
    Write-FunesLog "index[$Harness]: start"
    $rc = Invoke-Funes @('index', '--harness', $Harness)
    if ($rc -ne 0) {
        Write-FunesLog "index[$Harness]: FAILED (exit $rc)"
        return
    }
    Write-FunesLog "index[$Harness]: ok"
    $memory = Get-FunesBoundMemory
    if (-not $memory) { return }
    $pushed = Join-Path $Data 'pushed'
    if ([IO.File]::Exists($pushed) -and [IO.File]::GetLastWriteTimeUtc($pushed) -gt [DateTime]::UtcNow.AddMinutes(-$PushEvery)) { return }
    New-FunesStamp $pushed
    Invoke-FunesPush $memory
}

# A session boundary: index, retrying while a turn's worker holds the memory lock, then push to the
# bound memory. A push after a failed index misses the last turns, so it leaves the `pushed` stamp
# alone, and the next turn that indexes pushes them.
function Invoke-FunesBoundary {
    $indexed = $false
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        if ((Invoke-Funes @('index', '--harness', $Harness)) -eq 0) {
            Write-FunesLog "index[$Harness]: ok (before push)"
            $indexed = $true
            break
        }
        Write-FunesLog "index[$Harness]: busy or failed, retry $attempt"
        Start-Sleep -Seconds 2
    }
    $memory = Get-FunesBoundMemory
    if (-not $memory) {
        Write-FunesLog 'push: skipped (no memory bound)'
        return
    }
    if ($indexed) { New-FunesStamp (Join-Path $Data 'pushed') }
    Invoke-FunesPush $memory
}

# The worker: convert the rollout the payload names and the stale ones, then index and push, as a
# turn or, with `--publish`, as a boundary. It takes the payload's file with it.
function Invoke-FunesWorker([string]$payload, [string]$mode) {
    $stamp = "$FunesMark.$PID"
    try {
        . (Join-Path (Split-Path -Parent $Here) 'convert.ps1')
        $script:Funes = Find-RecordedFunes
        if (-not $script:Funes) {
            Write-FunesLog 'index ABORT: funes not found; skipping.'
            return
        }
        $script:Spool = Get-FunesRecord 'spool'
        if (-not $script:Spool) {
            Write-FunesLog 'convert ABORT: no spool recorded; re-run `funes add codex`.'
            return
        }
        $named = Get-CodexNamed $payload
        Set-FunesHubOrigin (Get-CodexVersion $named)
        New-FunesStamp $stamp
        if (-not $named) {
            Write-FunesLog 'convert: the payload named no readable rollout'
        } elseif (-not (Convert-CodexOne $named)) {
            Remove-FunesFile $stamp
        }
        Convert-CodexStale $named $stamp
        if ([IO.File]::Exists($stamp)) { Move-FunesFile $stamp $FunesMark }
        if ($mode -ceq '--publish') { Invoke-FunesBoundary } else { Invoke-FunesTurn }
    } catch {
        Write-FunesLog "index ABORT: $($_.Exception.Message)"
    } finally {
        Remove-FunesFile $payload
        Remove-FunesFile $stamp
    }
}

# The hook: copy the payload into a file, start the worker on it and return, so a turn never waits
# on the conversion or the embedder. The payload carries the last assistant message, which can
# outgrow a command line. Started through the shell, the worker holds none of the hook's handles,
# so Codex sees the hook end at once, and the worker outlives Codex. A failed launch is logged: it
# is not worth failing the turn over.
function Start-FunesWorker([string]$mode) {
    try {
        $payload = Join-Path ([IO.Path]::GetTempPath()) ('funes-payload.' + [IO.Path]::GetRandomFileName())
        $file = [IO.File]::Create($payload)
        try { [Console]::OpenStandardInput().CopyTo($file) } finally { $file.Dispose() }
        $line = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" --worker "' + $payload + '"'
        if ($mode) { $line += ' ' + $mode }
        # funes reads FUNES_HOME as given, and the worker runs in another directory.
        if ($env:FUNES_HOME -and -not [IO.Path]::IsPathRooted($env:FUNES_HOME)) { $env:FUNES_HOME = [IO.Path]::GetFullPath($env:FUNES_HOME) }
        Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $line -WindowStyle Hidden -WorkingDirectory $Data
    } catch {
        Write-FunesLog "index ABORT: $($_.Exception.Message)"
    }
}

# Entry point: `--worker <payload> [--publish]` runs the worker, anything else is the hook.
if ($args.Count -ge 2 -and $args[0] -ceq '--worker') {
    Invoke-FunesWorker $args[1] $args[2]
} else {
    Start-FunesWorker $args[0]
}
exit 0
