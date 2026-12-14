# Stable installed launcher. Every child resolves one immutable release.
[CmdletBinding(PositionalBinding=$false)]
param([ValidateSet('hotpl8','tick','status-print','audit-codex','setup-codex')][string]$Entry='hotpl8', [string]$InstallDirectory, [Parameter(ValueFromRemainingArguments=$true)][object[]]$Forward)
$ErrorActionPreference='Stop'
$root=if($InstallDirectory){[IO.Path]::GetFullPath($InstallDirectory)}else{$PSScriptRoot}
$config=Get-Content -LiteralPath (Join-Path $root 'delivery.json') -Raw -Encoding UTF8|ConvertFrom-Json
if($env:OS -eq 'Windows_NT'){
    $exe=Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
}else{
    # launchd does not inherit an interactive shell's PATH. Enrollment binds the
    # native wrapper explicitly (Homebrew's bare apphost may lack DOTNET_ROOT).
    $exe=[string]$config.powershell
    if(-not $exe -or -not [IO.Path]::IsPathRooted($exe) -or -not [IO.File]::Exists($exe)){
        throw 'Managed delivery requires an absolute enrolled PowerShell executable.'
    }
}
$env:HOTPL8_STATE_DIRECTORY=$config.stateDirectory
$env:HOTPL8_INSTALL_DIRECTORY=$root
# Legacy callers splat a hashtable into a compatibility shim without a param
# block. PowerShell preserves each named argument as '-Name:' plus its typed
# value. Native -File cannot bind a separate Boolean to a switch in Windows
# PowerShell 5.1: emit the flag for true and omit it for false instead.
$native=New-Object 'Collections.Generic.List[string]'
for($i=0;$i -lt $Forward.Count;$i++){
    $item=$Forward[$i]
    if($item -is [string] -and $item -match '^-[A-Za-z][A-Za-z0-9]*:$' -and $i+1 -lt $Forward.Count){
        $name=$item.TrimEnd(':');$i++;$value=$Forward[$i]
        if($value -is [bool] -or $value -is [Management.Automation.SwitchParameter]){
            if([bool]$value){$native.Add($name)}
        }elseif($null -ne $value){$native.Add($name);$native.Add([string]$value)}
        # A $null value is left out with its name, as if it was not given. Passed on as an
        # empty word it would ask a typed parameter to read "" now that empty words arrive.
    }else{$native.Add([string]$item)}
}
$Forward=$native.ToArray()
$command=if($Forward.Count){$Forward[0]}else{'watch'}
if($command.StartsWith('-')){
    for($i=0;$i+1 -lt $Forward.Count;$i++){if($Forward[$i] -ieq '-Command'){$command=$Forward[$i+1];break}}
}
$code=0
do{
    $lease=$null
    try{
        # Long-lived display/native-client sessions use immutable code and do not
        # hold the maintenance exclusion. Short operations and ticks drain first.
        $display=($Entry -eq 'hotpl8' -and $command -in @('watch','nyan','codex','mcp','update','delivery','preview'))
        # Auto also runs a long-lived client, but must pass through exit 75
        # without relaunching the client and sending the prompt again.
        if(-not $display -and -not ($Entry -eq 'hotpl8' -and $command -eq 'auto')){
            try{$lease=[IO.File]::Open((Join-Path $root 'runtime.lock'),'OpenOrCreate','ReadWrite','ReadWrite')}
            catch{if($Entry -in @('tick','status-print')){exit 0};throw 'HotPl8 is updating; retry shortly.'}
        }
        $current=Get-Content -LiteralPath (Join-Path $root 'current.json') -Raw -Encoding UTF8|ConvertFrom-Json
        if($current.sha -notmatch '^[a-f0-9]{40}$' -or $current.release -cne ('releases/'+$current.sha)){throw 'Invalid installed release pointer.'}
        $script=Join-Path (Join-Path $root $current.release) ($Entry+'.ps1')
        $words=@('-NoProfile','-ExecutionPolicy','Bypass','-File',$script)+@($Forward)
        if($env:OS -eq 'Windows_NT'){
            # Windows PowerShell 5.1 (and 7 before 7.3) passes `& $exe @words` on without
            # escaping a word's own double quotes, and drops an empty word, so
            # `hotpl8 agent -RequestJson '{"a":1}'` reached the release as {a:1}. The command
            # line is written here instead, each word quoted the way the C runtime reads it back
            # (src/common.ps1 ConvertTo-NativeArgument; this file stands alone), and handed over
            # whole through --%, which takes the rest of its line as it is and expands
            # %NAME% once. It stays `& $exe`, not Process.Start: a caller in a PowerShell
            # session (the app\*.ps1 shims) keeps the child's output in its pipeline and its
            # current folder. The variable holds only what the child's command line shows.
            $env:HOTPL8_LAUNCH_WORDS=(@($words|ForEach-Object{
                $word=[string]$_
                if($word.Length -gt 0 -and $word -notmatch '[\s"]'){$word}
                else{'"'+[regex]::Replace([regex]::Replace($word,'(\\*)"','$1$1\"'),'(\\+)$','$1$1')+'"'}
            }) -join ' ')
            try{
                & $exe --% %HOTPL8_LAUNCH_WORDS%
                $code=$LASTEXITCODE
            }finally{Remove-Item Env:HOTPL8_LAUNCH_WORDS -ErrorAction SilentlyContinue}
        }else{
            & $exe @words
            $code=$LASTEXITCODE
        }
    }finally{if($lease){$lease.Dispose()}}
}while($code -eq 75 -and $display)
exit $code
