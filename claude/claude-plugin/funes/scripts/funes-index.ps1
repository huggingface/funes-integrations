# Claude Code's hooks. Stop and SubagentStop index the turn just completed. With a memory bound,
# SessionStart and SessionEnd publish (`--publish`), and so does a turn once the last push is
# `$PushEvery` minutes old.
#
#   funes-index.ps1 [--publish]                       the hook: start the worker and return
#   funes-index.ps1 --worker <payload> [--publish]    the worker: convert, index, push
#
# No locking: `funes` serializes local-memory writes itself. A run that loses the lock exits
# non-zero, is logged, and the next turn re-sweeps the same content: indexing is idempotent.

$Here = $PSScriptRoot
$Log = Join-Path $Here 'funes-sync.log'
$Harness = 'claude'
# How old the last push gets, in minutes, before a turn pushes too. A push compacts the remote once
# enough rows sit unindexed there, so many small pushes compact it more often than a few large ones.
$PushEvery = 60
# How long a transcript goes unwritten, in minutes, before a turn's sweep converts it. Until then
# its session is taken to be running, and its own Stop converts it.
$Quiet = 5

. (Join-Path $Here 'common.ps1')

# One line into the log, appended whole: workers side by side share it.
function Write-FunesLog([string]$text) {
    $offset = [DateTimeOffset]::Now
    $invariant = [Globalization.CultureInfo]::InvariantCulture
    $line = $offset.ToString("yyyy-MM-dd'T'HH:mm:ss", $invariant) + $offset.ToString('zzz', $invariant).Replace(':', '') + ' ' + $text + "`n"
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

# The transcript the payload names: on SubagentStop the sub-agent's own (`agent_transcript_path`),
# else the session's (`transcript_path`). SubagentStop also fires for Claude Code's internal
# summarizer calls, whose transcript is never written
# (https://github.com/anthropics/claude-code/issues/91910).
function Get-ClaudeNamed([string]$payload) {
    $named = ''
    try {
        $hookEvent = ConvertFrom-FunesJson (Read-FunesText $payload)
        if ($hookEvent -is $script:FunesDict) {
            if ($hookEvent['transcript_path'] -is [string]) { $named = $hookEvent['transcript_path'] }
            if ($hookEvent['agent_transcript_path'] -is [string] -and $hookEvent['agent_transcript_path']) { $named = $hookEvent['agent_transcript_path'] }
        }
    } catch {}
    return $named
}

# Whether the payload is a sub-agent's stop.
function Test-ClaudeSubagentStop([string]$payload) {
    try {
        $hookEvent = ConvertFrom-FunesJson (Read-FunesText $payload)
        return ($hookEvent -is $script:FunesDict) -and ($hookEvent['hook_event_name'] -ceq 'SubagentStop')
    } catch {
        return $false
    }
}

# Convert one transcript into the spool, under its file stem:
#   <projects>\<dir>\<session id>.jsonl                       ->  <spool>\<session id>.funes.jsonl
#   <projects>\<dir>\<session id>\subagents\agent-<id>.jsonl  ->  <spool>\agent-<id>.funes.jsonl
# Returns whether the conversion went through. A missing transcript has nothing to convert.
function Convert-ClaudeOne([string]$src) {
    if (-not $src -or -not [IO.File]::Exists($src)) { return $true }
    $stem = Get-ClaudeStem $src
    try {
        Convert-ClaudeTranscript $src ([IO.Path]::Combine($script:Spool, "$stem.funes.jsonl")) (Join-Path $FunesRecords 'indexed')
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

# Convert the transcripts written since the `converted` mark, but `$named`: the sessions whose hook
# never fired (untrusted, timed out, a host that died mid-turn) and the sub-agents whose
# SubagentStop funes did not see. One written after `$last`, when it is given, waits for a later
# sweep. Before the first mark, the sweep starts from the `spool` record, which `setup.ps1 add`
# writes before it converts the history. A failed conversion drops `$stamp`.
function Convert-ClaudeStale([string]$named, [string]$stamp, $last) {
    $projects = Get-ClaudeProjects
    if (-not [IO.Directory]::Exists($projects)) { return }
    $since = $FunesMark
    if (-not [IO.File]::Exists($since)) { $since = Join-Path $FunesRecords 'spool' }
    foreach ($src in (Get-ClaudeTranscripts $projects ([IO.File]::GetLastWriteTimeUtc($since)))) {
        if (Test-FunesSamePath $src $named) { continue }
        if ($null -ne $last -and [IO.File]::GetLastWriteTimeUtc($src) -gt $last) { continue }
        if (-not (Convert-ClaudeOne $src)) { Remove-FunesFile $stamp }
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

# The Claude Code version that wrote a transcript: every record carries it, so its last lines
# settle it.
function Get-ClaudeVersion([string]$src) {
    if (-not $src -or -not [IO.File]::Exists($src)) { return '' }
    try { $lines = (Read-FunesText $src).TrimEnd([char]10).Split([char]10) } catch { return '' }
    $version = ''
    foreach ($line in ($lines | Select-Object -Last 20)) {
        try { $r = ConvertFrom-FunesJson ($line) } catch { continue }
        if ($r -is $script:FunesDict -and $r['version'] -is [string]) { $version = $r['version'] }
    }
    return $version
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
# session can end without SessionEnd firing (a conversation switched away, a window closed, a host
# disconnected).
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
    $pushed = Join-Path $FunesRecords 'pushed'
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
    if ($indexed) { New-FunesStamp (Join-Path $FunesRecords 'pushed') }
    Invoke-FunesPush $memory
}

# The worker: convert the transcript the payload names and the stale ones, then index and push, as a
# turn or, with `--publish`, as a boundary. It takes the payload's file with it.
#
# A sub-agent's stop converts the sub-agent's transcript alone. Its session's transcript changes
# while the sub-agents run, so a sweep at each of their stops would convert it whole each time. The
# session's own Stop converts it, and the sweeps take the rest: other sessions, and the turns Claude
# Code writes to a sub-agent's transcript after its stop.
#
# A turn's sweep stops `$Quiet` minutes back, and so does its mark: the sessions running beside it
# convert themselves. A boundary's sweep takes everything, as it publishes what every session holds.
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
            Write-FunesLog 'convert ABORT: no spool recorded; re-run `funes add claude`.'
            return
        }
        $named = Get-ClaudeNamed $payload
        Set-FunesHubOrigin (Get-ClaudeVersion $named)
        if (Test-ClaudeSubagentStop $payload) {
            [void](Convert-ClaudeOne $named)
        } else {
            $last = $null
            if ($mode -ceq '--publish') {
                New-FunesStamp $stamp
            } else {
                New-FunesStamp $stamp $Quiet
                $last = [IO.File]::GetLastWriteTimeUtc($stamp)
            }
            $converted = Convert-ClaudeOne $named
            Convert-ClaudeStale $named $stamp $last
            if ($converted -and [IO.File]::Exists($stamp)) { Move-FunesFile $stamp $FunesMark }
        }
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
# so Claude Code sees the hook end at once, and the worker outlives Claude Code. It runs in the
# temporary directory, as Windows deletes no directory a process runs in. A failed launch is
# logged: it is not worth failing the turn over.
function Start-FunesWorker([string]$mode) {
    try {
        $payload = Join-Path ([IO.Path]::GetTempPath()) ('funes-payload.' + [IO.Path]::GetRandomFileName())
        $file = [IO.File]::Create($payload)
        try { [Console]::OpenStandardInput().CopyTo($file) } finally { $file.Dispose() }
        $line = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" --worker "' + $payload + '"'
        if ($mode) { $line += ' ' + $mode }
        Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $line -WindowStyle Hidden -WorkingDirectory ([IO.Path]::GetTempPath())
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
