# Product operations for Local Delivery protocol 1. State is never rolled back.
[CmdletBinding()]
param(
    [ValidateSet('preflight','drain','activate','health','recover','components','inuse')][string]$Operation,
    [string]$InstallDirectory, [string]$ReleaseDirectory, [string]$StateDirectory
)
$ErrorActionPreference='Stop'
# The runner admits only the last stderr line, "delivery-error: <reason>", into the
# status feed. Only this product's own refusals qualify: a literal throw (exactly a
# RuntimeException from a throw statement) whose text names no Windows path. A
# .NET or cmdlet error may carry private paths and stays "Command failed". The
# whole error record still precedes it for an operator running this by hand.
trap{
    [Console]::Error.WriteLine(($_|Out-String).TrimEnd())
    $refusal=$_.Exception
    if($refusal.GetType() -eq [Management.Automation.RuntimeException] -and $refusal.WasThrownFromThrowStatement -and $refusal.Message -notmatch '[\\:]'){
        [Console]::Error.WriteLine('delivery-error: '+$refusal.Message)
    }
    exit 1
}
. (Join-Path $ReleaseDirectory 'src/common.ps1')
. (Join-Path $ReleaseDirectory 'src/config.ps1')
. (Join-Path $ReleaseDirectory 'src/providers/codex.ps1')
. (Join-Path $ReleaseDirectory 'src/t3-delivery.ps1')
. (Join-Path $ReleaseDirectory 'src/job-host.ps1')
. (Join-Path $ReleaseDirectory 'src/delivery-policy.ps1')
if($Operation -eq 'drain'){
    # Older runners also call drain under tick.lock before changing current.json.
    # Retain this ownership state even if activation later rolls code back.
    Set-Hotpl8DeliveryOwner $InstallDirectory $StateDirectory
}
if($Operation -eq 'components'){
    ConvertTo-Json -InputObject @(@(Get-Hotpl8T3DeliveryStatus $InstallDirectory $StateDirectory)+@(Get-Hotpl8JobComponentStatus $InstallDirectory)) -Depth 8
    exit 0
}
if($Operation -eq 'inuse'){
    # The runner removes old releases and previews only from this answer. A folder counts
    # as used when any process names it, or a T3 bridge reports the release it loaded; a
    # process list that cannot be read, a HotPl8 program whose command line cannot be read
    # (one started elevated), or a bridge whose release is unknown means nothing is removed.
    # Other programs hidden that way are not counted: an elevated Python on this machine
    # would otherwise hold every release for as long as it ran, and HotPl8's tasks never
    # start elevated.
    $paths=@();$refuse=$false
    try{
        foreach($proc in @(Get-CimInstance Win32_Process -ErrorAction Stop)){
            if(-not $proc.CommandLine -and $proc.Name -in @('hotpl8-native.exe','finite-host.exe')){$refuse=$true}
            $text=([string]$proc.ExecutablePath)+' '+([string]$proc.CommandLine)
            foreach($m in [regex]::Matches($text,'(?i)[\\/]releases[\\/]([a-f0-9]{40})(?![a-f0-9])')){$paths+=Join-Path $InstallDirectory ('releases/'+$m.Groups[1].Value.ToLowerInvariant())}
            foreach($m in [regex]::Matches($text,'(?i)[\\/]previews[\\/](pr-[0-9]+)[\\/]([a-f0-9]{40})(?![a-f0-9])')){$paths+=Join-Path $InstallDirectory ('previews/'+$m.Groups[1].Value.ToLowerInvariant()+'/'+$m.Groups[2].Value.ToLowerInvariant())}
        }
        foreach($bridge in @(Get-Hotpl8T3DeliveryStatus $InstallDirectory $StateDirectory)){
            if($bridge.unknownRunningProcesses -gt 0){$refuse=$true}
            foreach($sha in @($bridge.runningShas)){if($sha -match '^[a-f0-9]{40}$'){$paths+=Join-Path $InstallDirectory ('releases/'+$sha)}}
        }
    }catch{$refuse=$true}
    ConvertTo-Json -InputObject ([pscustomobject]@{refuse=$refuse;paths=@($paths|Select-Object -Unique)}) -Compress
    exit 0
}
if($Operation -in @('preflight','activate','health','recover')){
    $policy=Read-Hotpl8Json (Join-Path $StateDirectory 'policy.json')
    Assert-Hotpl8Policy $policy
    if($policy.codex){Assert-CodexPolicy $policy.codex}
    $build=Read-Hotpl8Json (Join-Path $ReleaseDirectory 'build-info.json')
    if($build.sha -notmatch '^[a-f0-9]{40}$'){throw 'Candidate has no exact source identity.'}
    # Cached status/doctor never contacts providers or authorizes account actions.
    $exe=Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
    $result=Invoke-Hotpl8Process $exe @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',(Join-Path $ReleaseDirectory 'hotpl8.ps1'),'doctor','-StateDirectory',$StateDirectory,'-AsJson') 30000
    if($result.exitCode -ne 0){throw 'Candidate policy/readiness validation failed.'}
}
if($Operation -in @('preflight','health')){
    # version, status and explain are answered by the compiled reader alone, so a release
    # whose reader does not start on this machine is never selected.
    . (Join-Path $ReleaseDirectory 'src/native.ps1')
    $answer=$null
    try{$answer=Invoke-Hotpl8NativeProcess (Get-Hotpl8NativePath $ReleaseDirectory) @('version','--root',$ReleaseDirectory)}catch{$answer=$null}
    if(-not $answer -or $answer.exitCode -ne 0){throw 'Candidate has no compiled reader that starts on this machine.'}
}
Sync-Hotpl8T3Delivery $Operation $InstallDirectory $ReleaseDirectory $StateDirectory
if($Operation -in @('activate','recover')){
    # hotpl8 asks a reader beside the installed launcher before it starts PowerShell
    # (docs/install.md, "The launcher"), and the scheduler starts the collector through the
    # same copy, so it is in place before the tasks are registered. Nothing here may stop an
    # activation: without these files every command and every wake still starts through
    # launch.ps1.
    try{
        . (Join-Path $ReleaseDirectory 'src/native.ps1')
        $shipped=Get-Hotpl8NativePath $ReleaseDirectory
        $launcher=Join-Path $ReleaseDirectory 'delivery/launch2.cmd'
        $handOff=Join-Path $ReleaseDirectory 'delivery/hotpl8.cmd'
        if((Test-Path -LiteralPath $shipped -PathType Leaf) -and (Test-Path -LiteralPath $launcher -PathType Leaf) -and (Test-Path -LiteralPath $handOff -PathType Leaf)){
            $beside=Join-Path $InstallDirectory 'hotpl8-native.exe'
            foreach($old in @(Get-ChildItem -LiteralPath $InstallDirectory -Filter 'hotpl8-native.*.old' -File)){try{Remove-Item -LiteralPath $old.FullName -Force}catch{}}
            if(-not (Test-Path -LiteralPath $beside -PathType Leaf) -or (Get-FileHash -LiteralPath $beside -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $shipped -Algorithm SHA256).Hash){
                # A reader that is answering cannot be written over, but it can be moved aside.
                if(Test-Path -LiteralPath $beside -PathType Leaf){Move-Item -LiteralPath $beside -Destination (Join-Path $InstallDirectory ('hotpl8-native.'+[guid]::NewGuid().ToString('N')+'.old'))}
                Copy-Item -LiteralPath $shipped -Destination $beside
            }
            # launch.cmd, which an installation of before keeps, starts PowerShell by its bare
            # name, and cmd looks for that in the current directory first. It is left as it is
            # for the sessions still running from it; launch2.cmd names PowerShell whole.
            $installed=Join-Path $InstallDirectory 'launch2.cmd'
            if(-not (Test-Path -LiteralPath $installed -PathType Leaf)){Copy-Item -LiteralPath $launcher -Destination $installed}
            # An installation enrolled before the reader has a launcher that starts PowerShell
            # for every command. Sessions started from it come back to it by position; the
            # hand-off is one line and shorter, so they end at the end of it. One enrolled
            # since has the hand-off to launch.cmd, which is not come back to at all.
            $door=Join-Path $InstallDirectory 'hotpl8.cmd'
            $enrolled="@echo off`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0launch.ps1`" -Entry hotpl8 %*`nexit /b %errorlevel%`n"
            $handedOver="@`"%~dp0launch.cmd`" %*`n"
            if(Test-Path -LiteralPath $door -PathType Leaf){
                $text=[IO.File]::ReadAllText($door).Replace("`r`n","`n")
                if($text -ceq $enrolled -or $text -ceq $handedOver){Copy-Item -LiteralPath $handOff -Destination $door -Force}
            }
        }
    }catch{}
    # Enrollment copies launch.ps1 once (delivery/setup.py), so a fix to it reached no
    # installation enrolled before it. Each activation brings it to the release's text.
    # PowerShell reads a script whole before it runs it, so a dashboard open from the old
    # copy goes on unharmed; the new text lands under another name and is moved in.
    try{
        $shippedLaunch=Join-Path $ReleaseDirectory 'delivery/launch.ps1'
        $installedLaunch=Join-Path $InstallDirectory 'launch.ps1'
        if((Test-Path -LiteralPath $shippedLaunch -PathType Leaf) -and (Test-Path -LiteralPath $installedLaunch -PathType Leaf) -and (Get-FileHash -LiteralPath $installedLaunch -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $shippedLaunch -Algorithm SHA256).Hash){
            $staged=$installedLaunch+'.'+[guid]::NewGuid().ToString('N')+'.new'
            Copy-Item -LiteralPath $shippedLaunch -Destination $staged
            try{Move-Item -LiteralPath $staged -Destination $installedLaunch -Force}finally{if(Test-Path -LiteralPath $staged){Remove-Item -LiteralPath $staged -Force}}
        }
    }catch{}
    $registration=Read-Hotpl8Json (Join-Path $InstallDirectory 'delivery.json')
    if($registration.scheduledJobs){
        # Enrolled native components update through the same verified release.
        # Hosts are immutable; updating Actions does not stop the admitted updater.
        & (Join-Path $ReleaseDirectory 'delivery/register.ps1') -InstallDirectory $InstallDirectory -Python $registration.python|Out-Null
        $registration=Read-Hotpl8Json (Join-Path $InstallDirectory 'delivery.json')
    }
    if($registration){
        $registration|Add-Member NoteProperty componentHealth $true -Force
        Write-Hotpl8Text (Join-Path $InstallDirectory 'delivery.json') ($registration|ConvertTo-Json -Depth 10) -NoBom
    }
    $owned=Read-Hotpl8Json (Join-Path $InstallDirectory 'installation.json')
    if($owned){
        $build=Read-Hotpl8Json (Join-Path $ReleaseDirectory 'build-info.json')
        $owned|Add-Member NoteProperty sourceSha $build.sha -Force
        $owned|Add-Member NoteProperty channel 'main' -Force
        $owned|Add-Member NoteProperty managedBy 'local-delivery' -Force
        $owned.version=(Get-Content -LiteralPath (Join-Path $ReleaseDirectory 'VERSION') -Raw).Trim()
        Write-Hotpl8Text (Join-Path $InstallDirectory 'installation.json') ($owned|ConvertTo-Json -Depth 6) -NoBom
    }
}
# No HotPl8 daemon is killed: the collector is a scheduled one-shot. The runner
# holds runtime.lock and tick.lock across activation, so the next wake selects
# the new immutable release. Dashboards hand off when the current pointer changes.
