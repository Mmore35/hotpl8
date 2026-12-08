# Collector ticks for delivery/observe.ps1: the side's own `hotpl8-native collect`, run in
# the lab with nothing of this machine's. Previews never run a collector; observe runs one
# only here. The collector may start three programs, cswap, Codex and PowerShell, and finds
# each on this machine when it is not named (native/src/cswap.rs resolve_executable,
# codex_read.rs Search::program, lane.rs powershell). So all three are always named, each a
# path inside the lab: cswap is a stub that answers `list` with the scenario's answer and
# refuses anything else, Codex and PowerShell name no file, so neither starts. The tick runs
# `--observe-only` under a policy in `monitor` mode, with a new environment that holds only
# the lab's home, temporary folders and the system folder on PATH.

# Writes the lab's programs and answers where each is. $Answer is what `cswap list --json`
# prints, as JSON text.
function New-ObserveTickPrograms([string]$Lab, [string]$Answer) {
    $bin = Join-Path $Lab 'bin'
    [void][IO.Directory]::CreateDirectory($bin)
    $encoding = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $bin 'cswap-list.json'), $Answer, $encoding)
    if ($env:OS -eq 'Windows_NT') {
        $cswap = Join-Path $bin 'cswap-stub.cmd'
        [IO.File]::WriteAllText($cswap, "@echo off`r`n>>`"%~dp0calls.log`" echo cswap %*`r`nif `"%1`"==`"list`" (type `"%~dp0cswap-list.json`" & exit /b 0)`r`nexit /b 1`r`n", (New-Object Text.ASCIIEncoding))
    } else {
        $cswap = Join-Path $bin 'cswap-stub'
        [IO.File]::WriteAllText($cswap, "#!/bin/sh`nhere=`"`$(dirname `"`$0`")`"`necho `"cswap `$*`" >> `"`$here/calls.log`"`nif [ `"`$1`" = list ]; then cat `"`$here/cswap-list.json`"; exit 0; fi`nexit 1`n", $encoding)
        & chmod 755 $cswap
    }
    $ending = if ($env:OS -eq 'Windows_NT') { '.exe' } else { '' }
    return [pscustomobject][ordered]@{ cswap = $cswap; codex = (Join-Path $bin ('codex-not-installed' + $ending)); powershell = (Join-Path $bin ('powershell-not-installed' + $ending)) }
}

# What cswap was asked, oldest first. Only `list --json` is a request observe allows.
function Get-ObserveTickCalls([string]$Lab) {
    $log = Join-Path (Join-Path $Lab 'bin') 'calls.log'
    if (-not [IO.File]::Exists($log)) { return @() }
    return @([IO.File]::ReadAllLines($log) | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

# Refuses a tick whose programs are not all named inside the lab: an empty name is the
# collector's cue to find the real one.
function Assert-ObserveTickPrograms($Programs, [string]$Lab) {
    $inside = [IO.Path]::GetFullPath($Lab).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    foreach ($name in 'cswap', 'codex', 'powershell') {
        $path = [string]$Programs.$name
        if (-not $path.Trim()) { throw "Refused: no $name is named, and the collector would find this machine's." }
        if (-not [IO.Path]::GetFullPath($path).StartsWith($inside, [StringComparison]::OrdinalIgnoreCase)) { throw "Refused: the $name named is outside the lab." }
    }
}

# Starts one wake of the side's collector and answers it to Wait-ObserveTick, so the two sides
# can wake at the same moment. A problem instead when it cannot start.
function Start-ObserveTick([string]$Reader, [string]$Root, [string]$State, [string]$Lab, $Programs) {
    Assert-ObserveTickPrograms $Programs $Lab
    if (-not [IO.File]::Exists($Reader)) { return [pscustomobject]@{ process = $null; problem = 'ships no compiled reader for this system' } }
    $home_ = Join-Path $Lab 'home'
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $Reader
    $words = @('collect', '--root', $Root, '--state', $State, '--cswap', $Programs.cswap, '--codex', $Programs.codex, '--powershell', $Programs.powershell, '--observe-only')
    $info.Arguments = ($words | ForEach-Object { if ($_ -and $_ -notmatch '[\s"]') { $_ } else { '"' + ($_ -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' } }) -join ' '
    $info.UseShellExecute = $false; $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true; $info.RedirectStandardInput = $true
    $info.WorkingDirectory = $Lab
    # A new environment, not this one less some names: nothing of this machine's is passed on.
    $info.EnvironmentVariables.Clear()
    if ($env:OS -eq 'Windows_NT') {
        foreach ($name in 'SystemRoot', 'SystemDrive', 'windir', 'OS', 'PATHEXT', 'NUMBER_OF_PROCESSORS', 'PROCESSOR_ARCHITECTURE') {
            $value = [Environment]::GetEnvironmentVariable($name)
            if ($value) { $info.EnvironmentVariables[$name] = $value }
        }
        $info.EnvironmentVariables['PATH'] = Join-Path $env:SystemRoot 'System32'
        $info.EnvironmentVariables['ComSpec'] = Join-Path $env:SystemRoot 'System32\cmd.exe'
    } else {
        $info.EnvironmentVariables['PATH'] = '/usr/bin:/bin'
    }
    $info.EnvironmentVariables['USERPROFILE'] = $home_; $info.EnvironmentVariables['HOME'] = $home_
    $info.EnvironmentVariables['LOCALAPPDATA'] = Join-Path $home_ 'AppData/Local'; $info.EnvironmentVariables['APPDATA'] = Join-Path $home_ 'AppData/Roaming'
    $info.EnvironmentVariables['TEMP'] = Join-Path $home_ 'Temp'; $info.EnvironmentVariables['TMP'] = Join-Path $home_ 'Temp'
    $info.EnvironmentVariables['HOTPL8_STATE_DIRECTORY'] = $State
    try { $process = [Diagnostics.Process]::Start($info) } catch { return [pscustomobject]@{ process = $null; problem = 'did not start: ' + $_.Exception.Message } }
    $process.StandardInput.Close()
    return [pscustomobject]@{ process = $process; out = $process.StandardOutput.ReadToEndAsync(); err = $process.StandardError.ReadToEndAsync(); problem = $null }
}

# Waits for a wake Start-ObserveTick began. Answers its exit and what it printed.
function Wait-ObserveTick($Tick, [int]$TimeoutMs = 60000) {
    if (-not $Tick.process) { return [pscustomobject]@{ exit = $null; output = ''; problem = $Tick.problem } }
    $process = $Tick.process
    try {
        if (-not $process.WaitForExit($TimeoutMs)) {
            try { $process.Kill() } catch {}
            return [pscustomobject]@{ exit = $null; output = ''; problem = "did not finish within $([int]($TimeoutMs / 1000)) s" }
        }
        $process.WaitForExit()
        $problem = $null
        if ($process.ExitCode -ne 0) { $problem = ('exit ' + $process.ExitCode + ': ' + $Tick.err.Result).Trim() }
        return [pscustomobject]@{ exit = $process.ExitCode; output = $Tick.out.Result; problem = $problem }
    } finally { $process.Dispose() }
}

# One wake of the side's collector, waited for.
function Invoke-ObserveTick([string]$Reader, [string]$Root, [string]$State, [string]$Lab, $Programs, [int]$TimeoutMs = 60000) {
    return Wait-ObserveTick (Start-ObserveTick $Reader $Root $State $Lab $Programs) $TimeoutMs
}

# What two sides that woke together, each in its own lab, cannot agree on, hidden so they
# compare: ISO times as <time>, generated ids as <id>, every count of seconds up to 99 (`read 4s ago`,
# `FROZEN · 4s`) as <s>, a forecast in seconds (`secondsToLimit`, which moves a second or two
# with the milliseconds between the wakes) as <forecast>, a stream key (a digest of the state
# folder's path) as <stream>, and the revision a build records of itself (a candidate built by
# CI records none; a release does).
function Hide-ObserveTickNoise([string]$Text) {
    $Text = [regex]::Replace($Text, '("secondsToLimit"\s*:\s*)-?\d+(\.\d+)?', '$1"<forecast>"')
    $Text = [regex]::Replace($Text, '("streamKey"\s*:\s*)"[0-9a-fA-F]{64}"', '$1"<stream>"')
    $Text = [regex]::Replace($Text, '\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)?', '<time>')
    $Text = [regex]::Replace($Text, ' *(?<![0-9A-Za-z])[0-9]{1,2}s(?![0-9A-Za-z])', ' <s>')
    $Text = [regex]::Replace($Text, ',\s*"runningSha"\s*:\s*("[^"]*"|null)', '')
    $Text = [regex]::Replace($Text, '"runningSha"\s*:\s*("[^"]*"|null)\s*,?\s*', '')
    # Only a whole id: the first 32 digits of a 40-digit revision are not one.
    return [regex]::Replace($Text, '(?<![0-9a-fA-F-])([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|[0-9a-fA-F]{32})(?![0-9a-fA-F-])', '<id>')
}
