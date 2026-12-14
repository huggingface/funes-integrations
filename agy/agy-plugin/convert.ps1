# Convert an Antigravity CLI transcript into a funes turns file (docs/funes-jsonl.md).
#
#   convert.ps1 [--session-id <id>] [--cwd <dir>] <transcript_full.jsonl> [out.funes.jsonl]
#
# The transcript is ~\.gemini\antigravity-cli\brain\<conversation id>\.system_generated\logs\
# transcript_full.jsonl. Without an output path the turns go to stdout. With one they are written
# through a temporary file and renamed, so a reader never sees a partial file.
#
# The session id is the conversation id: `<id>`, else the directory agy keeps the transcript in, else
# the file's stem. agy writes no working directory into a transcript, so `<dir>` is the one it names
# to its hooks.
#
# agy appends a line per step and never rewrites one, so each step is a turn, whatever its status: a
# command left running in the background says so, and its outcome comes as a later step. When a
# restarted server or retried turn reuses a `step_index`, later turns at that index take `-2`, `-3`,
# and so on, keeping earlier turn ids intact. A turn's role says who wrote it: `user` the human,
# `assistant` the model, `tool` the output of a call, and `system` agy itself.
#
# Dot-sourced, the script only defines its functions.

Add-Type -AssemblyName System.Web.Extensions

# .NET Framework's JSON reader and writer keep the case and the order of an object's keys. What the
# writer writes is made with ::new(), as it cannot read through the wrapper New-Object adds.
$script:FunesJson = [System.Web.Script.Serialization.JavaScriptSerializer]::new()
$script:FunesJson.MaxJsonLength = [int]::MaxValue
$script:FunesJson.RecursionLimit = 100000
$script:FunesDict = [System.Collections.Generic.Dictionary[string, object]]
$script:FunesList = [System.Collections.Generic.List[object]]
$script:FunesUtf8 = [System.Text.UTF8Encoding]::new($false)

# The reader takes a string spelled "\/Date(...)\/" for a date. With its slashes unescaped it is
# the same string, which the reader takes for text.
$script:FunesDateSlash = [regex]::new('(?<!\\)(?<b>(?:\\\\)*)\\/')

# The reader takes a `__type` key for a .NET type to make and throws, and the writer moves the key
# to the front of its object. So the key, in any of its JSON spellings, is read as a stand-in that
# the writer's output turns back into `__type`.
$script:FunesTypeName = [regex]::new('(?<!\\)((?:\\\\)*)"' + (@(foreach ($c in [char[]]'__type') {
                $hex = '{0:x4}' -f [int]$c
                '(?:' + $c + '|\\u' + (@(foreach ($d in [char[]]$hex) { if ($d -match '[a-f]') { "[$d$([char]::ToUpperInvariant($d))]" } else { $d } }) -join '') + ')'
            }) -join '') + '"')
$script:FunesTypeStandIn = '"__type' + [char]0xE000 + '"'
$script:FunesEscape = [string][char]92 + 'u'

# The writer escapes & ' < > and U+0085, U+2028 and U+2029, which jq writes as they are, and leaves
# DEL as it is, which jq escapes.
$script:FunesUnescapes = foreach ($c in 0x26, 0x27, 0x3c, 0x3e, 0x85, 0x2028, 0x2029) {
    , @([regex]::new('(?<!\\)((?:\\\\)*)\\u' + ('{0:x4}' -f $c)), ('${1}' + [char]$c))
}
$script:FunesDel = [string][char]0x7f
$script:FunesDelEscaped = '\u' + '007f'

# A block whose text is only whitespace is dropped. The set is Unicode White_Space.
$script:FunesNonBlank = [regex]::new('[^\t\n\x0b\f\r \x85\xa0' + [char]0x1680 + [char]0x2000 + '-' + [char]0x200a +
    [char]0x2028 + [char]0x2029 + [char]0x202f + [char]0x205f + [char]0x3000 + ']')

# What the human typed. agy hands it to the model wrapped in <USER_REQUEST>, followed by context of
# its own (the local time, a setting the human changed).
$script:AgyRequest = [regex]::new('<USER_REQUEST>\r?\n?([\s\S]*?)\r?\n?</USER_REQUEST>')

# A value as compact JSON, spelled as jq spells it.
function ConvertTo-FunesJson($v) {
    $s = $script:FunesJson.Serialize($v)
    if ($s.IndexOf('\u', [StringComparison]::Ordinal) -ge 0) {
        foreach ($u in $script:FunesUnescapes) { $s = $u[0].Replace($s, $u[1]) }
    }
    if ($s.IndexOf($script:FunesDel, [StringComparison]::Ordinal) -ge 0) {
        $s = $s.Replace($script:FunesDel, $script:FunesDelEscaped)
    }
    if ($s.IndexOf($script:FunesTypeStandIn, [StringComparison]::Ordinal) -ge 0) {
        $s = $s.Replace($script:FunesTypeStandIn, '"__type"')
    }
    return $s
}

# Throws when the text is not JSON.
function ConvertFrom-FunesJson([string]$text) {
    if ($text.Contains('__type') -or $text.Contains($script:FunesEscape)) { $text = $script:FunesTypeName.Replace($text, '${1}' + $script:FunesTypeStandIn) }
    if ($text.Contains('\/Date(')) { $text = $script:FunesDateSlash.Replace($text, '${b}/') }
    return , $script:FunesJson.DeserializeObject($text)
}

# A file's text, read while its writer may still hold it open.
function Read-FunesText([string]$path) {
    $stream = [System.IO.FileStream]::new($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        return [System.IO.StreamReader]::new($stream, $script:FunesUtf8, $true).ReadToEnd()
    } finally {
        $stream.Dispose()
    }
}

# Every line of a JSONL text that parses as a JSON object, in order. A line that does not parse is
# dropped the way a whole-file reader drops a partial trailing write.
function Read-FunesRecords([string]$text) {
    $records = $script:FunesList::new()
    foreach ($line in $text.Split([char]10)) {
        if ($line.Length -eq 0) { continue }
        try { $r = ConvertFrom-FunesJson $line } catch { continue }
        if ($r -is $script:FunesDict) { $records.Add($r) }
    }
    return , $records
}

# Lines, as files spell them: LF-ended UTF-8 without a byte-order mark.
function Write-FunesLines([string]$path, $lines) {
    $text = ''
    if ($lines.Count) { $text = [string]::Join("`n", $lines) + "`n" }
    [IO.File]::WriteAllText($path, $text, $script:FunesUtf8)
}

function Write-FunesStdout($lines) {
    if (-not $lines.Count) { return }
    $bytes = $script:FunesUtf8.GetBytes([string]::Join("`n", $lines) + "`n")
    $out = [Console]::OpenStandardOutput()
    $out.Write($bytes, 0, $bytes.Length)
    $out.Flush()
}

# Lines into `$out` through a temporary file in its directory, stamped with the time of `$src`, so
# funes drains the spool newest session first rather than in the order the seed converted them.
# The suffix must not be `.jsonl`: one stray `.jsonl` file rejects a whole turns directory.
function Write-FunesTurns([string]$out, $lines, [string]$src) {
    $tmp = "$out.tmp.$PID"
    try {
        Write-FunesLines $tmp $lines
        [IO.File]::SetLastWriteTimeUtc($tmp, [IO.File]::GetLastWriteTimeUtc($src))
        Move-FunesTurns $tmp $out
    } finally {
        if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
    }
}

# `$tmp` into the place of `$out` in one step: whoever reads `$out` finds the old turns or the new,
# never neither. Another converter or funes draining the spool can change whether `$out` exists
# between the look and the move, so the move is tried again.
function Move-FunesTurns([string]$tmp, [string]$out) {
    for ($attempt = 1; ; $attempt++) {
        try {
            if ([IO.File]::Exists($out)) { [IO.File]::Replace($tmp, $out, [NullString]::Value) } else { [IO.File]::Move($tmp, $out) }
            return
        } catch [System.IO.IOException] {
            if ($attempt -ge 5) { throw }
            Start-Sleep -Milliseconds (20 * $attempt)
        }
    }
}

# The conversation a transcript belongs to: the directory agy keeps it in,
#   <brain>\<id>\.system_generated\logs\transcript_full.jsonl  ->  <id>
# else the file's stem.
function Get-AgySession([string]$src) {
    $logs = [IO.Path]::GetDirectoryName($src)
    if ([IO.Path]::GetFileName($src) -ceq 'transcript_full.jsonl' -and [IO.Path]::GetFileName($logs) -ceq 'logs') {
        $generated = [IO.Path]::GetDirectoryName($logs)
        if ([IO.Path]::GetFileName($generated) -ceq '.system_generated') {
            $conversation = [IO.Path]::GetDirectoryName($generated)
            if ($conversation) { return [IO.Path]::GetFileName($conversation) }
        }
    }
    return [IO.Path]::GetFileNameWithoutExtension($src)
}

function New-AgyBlock([string]$type, [string]$text) {
    $o = $script:FunesDict::new()
    $o['block_type'] = $type
    $o['text'] = $text
    return $o
}

# `$v` when it is text that is not only whitespace, else $null.
function Get-AgyText($v) {
    if ($v -is [string] -and $script:FunesNonBlank.IsMatch($v)) { return $v }
    return $null
}

# The text of a step neither the human nor the model wrote: what it holds, else the error it ended
# on.
function Get-AgyStepText($step) {
    $t = Get-AgyText $step['content']
    if ($null -eq $t) { $t = Get-AgyText $step['error'] }
    return $t
}

function ConvertTo-AgyUserBlocks($step) {
    $blocks = $script:FunesList::new()
    $t = $step['content']
    if ($t -is [string]) {
        $m = $script:AgyRequest.Match($t)
        if ($m.Success) { $t = $m.Groups[1].Value }
        $t = Get-AgyText $t
        if ($null -ne $t) { $blocks.Add((New-AgyBlock 'text' $t)) }
    }
    return , $blocks
}

# What the model wrote, in the order it wrote it: its thinking, its answer, then its calls, each named
# after its tool, with its arguments as JSON.
function ConvertTo-AgyModelBlocks($step) {
    $blocks = $script:FunesList::new()
    $t = Get-AgyText $step['thinking']
    if ($null -ne $t) { $blocks.Add((New-AgyBlock 'thinking' $t)) }
    $t = Get-AgyText $step['content']
    if ($null -ne $t) { $blocks.Add((New-AgyBlock 'text' $t)) }
    $calls = $step['tool_calls']
    if ($calls -is [object[]]) {
        foreach ($c in $calls) {
            if (-not ($c -is $script:FunesDict)) { continue }
            $b = New-AgyBlock 'tool_use' (ConvertTo-FunesJson $c['args'])
            if ($c['name'] -is [string]) { $b['tool_name'] = $c['name'] }
            $blocks.Add($b)
        }
    }
    return , $blocks
}

function Test-AgyNumber($v) { return $v -is [int] -or $v -is [long] -or $v -is [decimal] -or $v -is [double] }

# A transcript's text as turns lines.
function ConvertFrom-AgyTranscript([string]$text, [string]$sid, [string]$cwd, [string]$harness) {
    $lines = [System.Collections.Generic.List[string]]::new()
    # Each call of a PLANNER_RESPONSE at step P runs as the GENERIC step at P + 1 + i. Keying
    # `$pending` by that step index rather than a single queue keeps calls matched to their outputs
    # when an old and a restarted server interleave steps. Any step at index k consumes pending[k].
    $pending = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $seen = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
    foreach ($step in (Read-FunesRecords $text)) {
        if (-not (Test-AgyNumber $step['step_index'])) { continue }
        $key = "$($step['step_index'])"
        $name = $null
        if ($pending.ContainsKey($key)) {
            $name = $pending[$key]
            [void]$pending.Remove($key)
        }
        $type = $step['type']
        $model = $null
        if ($type -ceq 'USER_INPUT') {
            $role = $(if ($step['source'] -ceq 'USER_EXPLICIT') { 'user' } else { 'system' })
            $blocks = ConvertTo-AgyUserBlocks $step
        } elseif ($type -ceq 'PLANNER_RESPONSE') {
            $calls = $step['tool_calls']
            if ($calls -is [object[]]) {
                $offset = 1
                foreach ($c in $calls) {
                    if (-not ($c -is $script:FunesDict)) { continue }
                    $callName = $null
                    if ($c['name'] -is [string]) { $callName = $c['name'] }
                    $pending["$($step['step_index'] + $offset)"] = $callName
                    $offset++
                }
            }
            $role = 'assistant'
            $blocks = ConvertTo-AgyModelBlocks $step
            $model = Get-AgyText $step['model']
        } elseif ($type -ceq 'GENERIC') {
            $role = 'tool'
            $blocks = $script:FunesList::new()
            $t = Get-AgyStepText $step
            if ($null -ne $t) {
                $b = New-AgyBlock 'tool_result' $t
                if ($null -ne $name) { $b['tool_name'] = $name }
                # The status of the step says whether the call failed. A call left running has no
                # outcome yet: it comes as a later step.
                if ($step['status'] -ceq 'ERROR') { $b['is_error'] = $true } elseif ($step['status'] -ceq 'DONE') { $b['is_error'] = $false }
                $blocks.Add($b)
            }
        } else {
            $role = 'system'
            $blocks = $script:FunesList::new()
            $t = Get-AgyStepText $step
            if ($null -ne $t) { $blocks.Add((New-AgyBlock 'text' $t)) }
        }
        if (-not $blocks.Count) { continue }
        $n = 1
        if ($seen.ContainsKey($key)) { $n = $seen[$key] + 1 }
        $seen[$key] = $n
        $uuid = $(if ($n -gt 1) { "$sid-$key-$n" } else { "$sid-$key" })
        $turn = $script:FunesDict::new()
        $turn['format'] = 1
        $turn['session_id'] = $sid
        if ($cwd) { $turn['cwd'] = $cwd }
        $turn['turn_uuid'] = $uuid
        $turn['seq'] = $lines.Count
        if ($step['created_at'] -is [string]) { $turn['ts'] = $step['created_at'] }
        $turn['role'] = $role
        if ($null -ne $model) { $turn['model'] = $model }
        $turn['blocks'] = $blocks
        $turn['harness'] = $harness
        $lines.Add((ConvertTo-FunesJson $turn))
    }
    return , $lines
}

function Convert-AgyTranscript([string]$src, [string]$out, [string]$sid = '', [string]$cwd = '') {
    if (-not $sid) { $sid = Get-AgySession $src }
    $harness = $env:FUNES_AGENT_ID
    if (-not $harness) { $harness = 'agy' }
    $lines = ConvertFrom-AgyTranscript (Read-FunesText $src) $sid $cwd $harness
    if ($out) { Write-FunesTurns $out $lines $src } else { Write-FunesStdout $lines }
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    $usage = 'usage: convert.ps1 [--session-id <id>] [--cwd <dir>] <transcript_full.jsonl> [out.funes.jsonl]'
    $argv = @($args)
    $sid = ''
    $cwd = ''
    while ($argv.Count -and ($argv[0] -ceq '--session-id' -or $argv[0] -ceq '--cwd')) {
        if ($argv.Count -lt 2) { [Console]::Error.WriteLine($usage); exit 2 }
        if ($argv[0] -ceq '--cwd') { $cwd = $argv[1] } else { $sid = $argv[1] }
        $argv = @($argv | Select-Object -Skip 2)
    }
    if ($argv.Count -lt 1 -or $argv.Count -gt 2 -or $argv[0].StartsWith('-')) {
        [Console]::Error.WriteLine($usage)
        exit 2
    }
    if (-not [IO.File]::Exists($argv[0])) {
        [Console]::Error.WriteLine("convert: cannot read $($argv[0])")
        exit 1
    }
    $out = ''
    if ($argv.Count -eq 2) { $out = $argv[1] }
    try {
        Convert-AgyTranscript $argv[0] $out $sid $cwd
    } catch {
        [Console]::Error.WriteLine("convert: $($_.Exception.Message)")
        exit 1
    }
    exit 0
}
