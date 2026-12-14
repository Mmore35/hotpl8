# Explicit native sign-in only. No provider prompts, global logout, or token copying.
function New-Hotpl8OnboardingProcess([string]$Executable,[string[]]$Arguments,[string]$AccountHome,[string]$Provider,[switch]$PreserveProfileBindings) {
    $psi=New-Object Diagnostics.ProcessStartInfo
    $psi.FileName=$Executable;$psi.UseShellExecute=$false;$psi.CreateNoWindow=$true
    $psi.Arguments=(@($Arguments|ForEach-Object{ConvertTo-NativeArgument $_}) -join ' ')
    if([IO.Path]::GetExtension($Executable) -in @('.cmd','.bat','.ps1')){throw 'A native executable is required.'}
    $psi.RedirectStandardInput=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
    $psi.StandardOutputEncoding=New-Object Text.UTF8Encoding($false)
    foreach($key in @('OPENAI_API_KEY','CODEX_API_KEY','CODEX_ACCESS_TOKEN','CODEX_SQLITE_HOME','ANTHROPIC_API_KEY','ANTHROPIC_AUTH_TOKEN','CLAUDE_CODE_OAUTH_TOKEN','CLAUDE_CODE_USE_BEDROCK','CLAUDE_CODE_USE_VERTEX','CLAUDE_CODE_USE_FOUNDRY')){$psi.EnvironmentVariables.Remove($key)}
    if(-not $PreserveProfileBindings){$psi.EnvironmentVariables.Remove('CLAUDE_SECURESTORAGE_CONFIG_DIR')}
    if($AccountHome){
        $psi.WorkingDirectory=$AccountHome
        $psi.EnvironmentVariables[$(if($Provider -eq 'codex'){'CODEX_HOME'}else{'CLAUDE_CONFIG_DIR'})]=$AccountHome
    }
    return $psi
}
function Invoke-Hotpl8NativeCapture([string]$Executable,[string[]]$Arguments,[string]$AccountHome,[int]$TimeoutMs=20000,[switch]$PreserveProfileBindings) {
    return Invoke-Hotpl8ProcessInfo (New-Hotpl8OnboardingProcess $Executable $Arguments $AccountHome claude -PreserveProfileBindings:$PreserveProfileBindings) $TimeoutMs
}
function Get-Hotpl8ClaudeExecutable {return (Get-Command claude -ErrorAction Stop).Source}
# Claude hands BROWSER the link it would open itself. That link returns to Claude's own
# localhost listener, so the sign-in finishes when the page loads, with no code to paste.
# This private shim only records it: opening it is the client's, because a tab opened by
# this hidden worker lands behind other windows. Measured with Claude Code 2.1.325 on
# Windows: one quoted URL argument, from folders with and without spaces in their names.
function New-Hotpl8SignInShim([string]$Folder) {
    if($env:OS -eq 'Windows_NT'){
        $path=Join-Path $Folder 'hotpl8-sign-in.cmd'
        # %~dp0 keeps the folder out of the script, and the leading redirection adds no space.
        [IO.File]::WriteAllText($path,"@echo off`r`n>>`"%~dp0sign-in.link`" echo(%*`r`n")
    }else{
        $path=Join-Path $Folder 'hotpl8-sign-in'
        [IO.File]::WriteAllText($path,"#!/bin/sh`nprintf '%s\n' `"`$*`" >> `"`$(dirname `"`$0`")/sign-in.link`"`n")
        [IO.File]::SetUnixFileMode($path,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    }
    return $path
}
# The first recorded link that sends the sign-in back to this machine's localhost.
function Read-Hotpl8SignInLink([string]$Path) {
    if(-not (Test-Path -LiteralPath $Path)){return $null}
    # The worker may see the file while the browser script still has it open.
    try{$text=[IO.File]::ReadAllText($Path)}catch [IO.IOException]{return $null}
    if($text.Length -gt 65536){return $null}
    foreach($line in $text -split "`r?`n"){
        $value=$line.Trim().Trim('"').Trim()
        if($value -cnotmatch '^https://(?:claude\.com|claude\.ai)/[^\s"]+$'){continue}
        $uri=$null
        if(-not [uri]::TryCreate($value,'Absolute',[ref]$uri)){continue}
        $redirect=[regex]::Match($uri.Query,'[?&]redirect_uri=([^&]+)')
        if($redirect.Success -and [uri]::UnescapeDataString($redirect.Groups[1].Value) -cmatch '^http://localhost:[0-9]{1,5}/callback$'){return $value}
    }
    return $null
}
function Get-Hotpl8ClaudeRegistration([string]$Directory,[string]$Slot) {
    $policy=Read-Hotpl8Json (Join-Path $Directory 'policy.json')
    $registrations=@(Get-Hotpl8ConfiguredProviders $policy|Where-Object driver -EQ 'claude-cswap'|ForEach-Object id)
    Get-Hotpl8ProviderAccounts $policy|Where-Object {$_.provider -in $registrations -and [string]$_.slot -ceq $Slot}
}
# Check the live inventory again after the browser returns. The active account or
# enrollment may have changed while the user was signing in. cswap add writes the
# signed-in identity even if it differs from the one the user meant to renew.
function Test-Hotpl8ClaudeRenewal([string]$Directory,$Operation,$Identity) {
    $message=$null
    $slot=([string]$Operation.renewId) -creplace '^claude-',''
    $registered=@(Get-Hotpl8ClaudeRegistration $Directory $slot)
    $list=Invoke-Hotpl8Process (Resolve-CswapExecutable '') @('list','--json') (Get-CswapReadTimeoutMs)
    if($list.exitCode -ne 0){throw 'Native inventory unavailable.'}
    $data=$list.output|ConvertFrom-Json
    if($data.schemaVersion -ne 1 -or -not $data.PSObject.Properties['activeAccountNumber']){throw 'Native inventory unsupported.'}
    $rows=@($data.accounts|Where-Object {[string]$_.number -ceq $slot -and $_.accountType -ne 'api_key'})
    if($registered.Count -ne 1 -or $rows.Count -ne 1 -or -not $rows[0].email){
        $message='This Claude account is no longer available for renewal. Run hotpl8 refresh and check your accounts.'
    }elseif([string]$data.activeAccountNumber -ceq $slot -or $rows[0].active){
        $message='Claude Code is using this account. Run /login in Claude Code to renew it.'
    }elseif($Identity){
        $matches=@($data.accounts|Where-Object {$_.email -eq $Identity.email -and [string]$_.organizationUuid -eq [string]$Identity.orgId})
        if($matches.Count -ne 1 -or [string]$matches[0].number -cne $slot){
            $message='The browser signed in to a different account or organization. No account was added or renewed. Retry with the requested account in another browser profile.'
        }
    }
    if($message){
        $Operation.handoff=$null
        Set-Hotpl8OnboardingPhase $Directory $Operation failed $message
        return $false
    }
    return $true
}
function Add-Hotpl8NativeClaudeAccount([string]$Directory,$Operation,[switch]$Existing) {
    $profile=if($Existing){$env:CLAUDE_CONFIG_DIR}else{$Operation.selected.home}
    $exe=Get-Hotpl8ClaudeExecutable
    $status=Invoke-Hotpl8NativeCapture $exe @('auth','status','--json') $profile -PreserveProfileBindings:$Existing
    if($status.exitCode -ne 0){return $null}
    $identity=$status.output|ConvertFrom-Json
    if(-not $identity.loggedIn -or $identity.authMethod -ne 'claude.ai' -or -not $identity.email){return $null}
    if($Operation.renew -and -not (Test-Hotpl8ClaudeRenewal $Directory $Operation $identity)){return $null}
    $cswap=Resolve-CswapExecutable ''
    $capture=Invoke-Hotpl8NativeCapture $cswap @('add') $profile -PreserveProfileBindings:$Existing
    if($capture.exitCode -ne 0){throw 'Native capture did not complete.'}
    $inventory=Invoke-Hotpl8Process $cswap @('list','--json') (Get-CswapReadTimeoutMs)
    if($inventory.exitCode -ne 0){throw 'Native inventory unavailable.'}
    $data=$inventory.output|ConvertFrom-Json
    $matches=@($data.accounts|Where-Object { $_.email -eq $identity.email -and (-not $identity.orgId -or $_.organizationUuid -eq $identity.orgId) })
    if($data.schemaVersion -ne 1 -or $matches.Count -ne 1){throw 'Captured identity is ambiguous.'}
    $row=$matches[0]
    return [pscustomobject]@{id=('claude-'+$row.number);provider='claude';label=('Claude account '+$row.number);home=$profile;slot=[string]$row.number;enrolled=$false;status=[string]$row.usageStatus}
}
function Connect-Hotpl8NativeAccount([string]$Directory,$Operation) {
    $provider=$Operation.provider
    # Stable across retries; a successful sign-in survives interruption and quota failures.
    if(-not $Operation.selected){
        $nativeRoot=New-Hotpl8PrivateDirectory (Join-Path $Directory 'accounts')
        $native=New-Hotpl8PrivateDirectory (Join-Path $nativeRoot ($provider+'-'+$Operation.id+'-'+[int]$Operation.attempt))
        $Operation.selected=[pscustomobject]@{id=$Operation.id;provider=$provider;label='';home=$native;slot='';enrolled=$false;status='unknown'}
        Save-Hotpl8Onboarding $Directory $Operation
    }
    $native=$Operation.selected.home
    $proc=$null
    try{
        if($provider -eq 'codex'){
            $existing=Read-CodexQuota $native '' (Get-CodexReadBudgetMs) -IdentityOnly
            if($existing.status -eq 'ok'){return $Operation.selected}
            $exe=Resolve-CodexExecutable ''
            $psi=New-Hotpl8OnboardingProcess $exe @('app-server','--stdio') $native codex
            $proc=Start-CodexQuotaProcess $psi
            $errors=$proc.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
            $clock=[Diagnostics.Stopwatch]::StartNew()
            $null=Invoke-CodexRpc $proc $clock 15000 1 initialize @{clientInfo=@{name='hotpl8-onboarding';version='1'}}
            $proc.StandardInput.WriteLine('{"method":"initialized"}');$proc.StandardInput.Flush()
            $kind=if($Operation.deviceCode){'chatgptDeviceCode'}else{'chatgpt'}
            $login=Invoke-CodexRpc $proc $clock 30000 2 'account/login/start' @{type=$kind}
            $url=if($Operation.deviceCode){[string]$login.verificationUrl}else{[string]$login.authUrl}
            $uri=[uri]$url
            if($uri.Scheme -ne 'https' -or $uri.Host -notin @('auth.openai.com','chatgpt.com','auth0.openai.com')){throw 'Unexpected native sign-in origin.'}
            $Operation.handoff=[pscustomobject]@{url=$url;code=$(if($Operation.deviceCode){$login.userCode}else{$null});kind=$(if($Operation.deviceCode){'device_code'}else{'browser'});expiresAt=[datetimeoffset]::UtcNow.AddMinutes(15).ToString('o')}
            Set-Hotpl8OnboardingPhase $Directory $Operation 'awaiting_sign_in' 'Complete provider sign-in. HotPl8 is waiting and will finish automatically.'
            $line=$null;$done=$false
            while($clock.Elapsed.TotalMinutes -lt 15){
                if(Test-Hotpl8OnboardingCanceled $Directory $Operation){
                    $proc.StandardInput.WriteLine((@{id=3;method='account/login/cancel';params=@{loginId=$login.loginId}}|ConvertTo-Json -Compress));$proc.StandardInput.Flush();return $null
                }
                if(-not $line){$line=$proc.StandardOutput.ReadLineAsync()}
                if($line.Wait(200)){
                    $text=$line.Result;$line=$null
                    if($null -eq $text){break}
                    if($text.Length -gt 1048576){throw 'Native response exceeded limit.'}
                    $event=$text|ConvertFrom-Json
                    if($event.method -eq 'account/login/completed' -and $event.params.loginId -eq $login.loginId){
                        if(-not $event.params.success){throw 'Native sign-in failed.'}
                        $done=$true;break
                    }
                }
            }
            if(-not $done){throw 'Native sign-in expired.'}
            return $Operation.selected
        }
        if($Operation.renew -and -not (Test-Hotpl8ClaudeRenewal $Directory $Operation)){return $null}
        $captured=Add-Hotpl8NativeClaudeAccount $Directory $Operation
        if($Operation.phase -eq 'failed'){return $null}
        if($captured){return $captured}
        $exe=Get-Hotpl8ClaudeExecutable
        Initialize-Hotpl8LoginReader
        # Claude prints a link whose page shows a code to paste back, and keeps
        # stdin open for that code, which submit_code delivers through a private
        # file. The link it hands BROWSER (the shim above) finishes by itself on
        # this machine; the handoff carries it as localUrl, and the printed link
        # stays for another browser or device.
        # A rejected code ends the native login; a fresh one (new link) replaces it.
        $clock=[Diagnostics.Stopwatch]::StartNew();$codePath=(Get-Hotpl8OnboardingPath $Directory $Operation.id)+'.code'
        $credentials=Join-Path $native '.credentials.json';$starts=0;$failure=$null
        $shim=New-Hotpl8SignInShim $native;$linkPath=Join-Path $native 'sign-in.link'
        while($true){
            $starts++;$codeSent=$false;$signedInAt=$null;$streams=@();$printed=$null;$printedAt=$null;$localUrl=$null
            if(Test-Path -LiteralPath $codePath){Remove-Item -LiteralPath $codePath -Force}
            if(Test-Path -LiteralPath $linkPath){Remove-Item -LiteralPath $linkPath -Force}
            $stamp=if(Test-Path -LiteralPath $credentials){(Get-Item -LiteralPath $credentials).LastWriteTimeUtc}else{$null}
            $psi=New-Hotpl8OnboardingProcess $exe @('auth','login','--claudeai') $native claude
            $psi.EnvironmentVariables['BROWSER']=$shim
            $proc=Start-CodexQuotaProcess $psi
            foreach($reader in @($proc.StandardOutput,$proc.StandardError)){$streams+=@{reader=(New-Object HotPl8.NativeLoginReader($reader.BaseStream));text='';errors=[object]::ReferenceEquals($reader,$proc.StandardError)}}
            $Operation.handoff=$null
            $reason=if($starts -eq 1){''}elseif($failure -eq 'rejected'){'Claude did not accept that code. It may have expired or come from an earlier sign-in page. '}else{'Claude could not finish that sign-in. '}
            Set-Hotpl8OnboardingPhase $Directory $Operation 'awaiting_sign_in' ($reason+'Preparing the Claude sign-in page.')
            $failure=$null
            while($clock.Elapsed.TotalMinutes -lt 15){
                # One last read after exit keeps Claude's final outcome line.
                $exited=$proc.HasExited;if($exited){Start-Sleep -Milliseconds 300}
                if(Test-Hotpl8OnboardingCanceled $Directory $Operation){return $null}
                foreach($stream in $streams){
                    if($stream.reader.LimitExceeded){throw 'Native output exceeded limit.'}
                    while($null -ne ($bytes=$stream.reader.Take())){
                        $stream.text+=[Text.Encoding]::UTF8.GetString($bytes)
                        if($stream.errors){
                            # Only known native outcomes are acted on; error text is never stored.
                            while(($end=$stream.text.IndexOf("`n")) -ge 0){
                                $line=$stream.text.Substring(0,$end).Trim();$stream.text=$stream.text.Substring($end+1)
                                if($codeSent -and $line.StartsWith('Invalid code.')){
                                    # Claude keeps waiting after a malformed code, so accept another.
                                    $codeSent=$false;$Operation.handoff.codeReceived=$false
                                    Set-Hotpl8OnboardingPhase $Directory $Operation 'awaiting_sign_in' 'That code was incomplete. Copy the whole code and paste it again.'
                                }elseif($line.StartsWith('Login failed:')){$failure=$(if($line -match 'status code 400'){'rejected'}else{'failed'})}
                            }
                        }else{
                            # A pipe chunk can end halfway through a valid-looking URL.
                            # Wait for the native output delimiter before exposing the handoff.
                            $match=[regex]::Match($stream.text,'https://(?:claude\.com|claude\.ai|platform\.claude\.com|console\.anthropic\.com)/[^\s\x1b]+(?=[\s\x1b])')
                            if($match.Success -and -not $printed){$printed=$match.Value;$printedAt=$clock.Elapsed.TotalSeconds}
                        }
                        if($stream.text.Length -gt 16384){$stream.text=$stream.text.Substring($stream.text.Length-8192)}
                    }
                }
                if(-not $localUrl){$localUrl=Read-Hotpl8SignInLink $linkPath}
                # Claude prints its link as it calls BROWSER, so the handoff waits briefly for
                # the link that finishes by itself rather than offer the paste link first.
                if($printed -and -not $Operation.handoff -and ($localUrl -or $exited -or $clock.Elapsed.TotalSeconds-$printedAt -ge 3)){
                    $Operation.handoff=[pscustomobject]@{url=$printed;localUrl=$localUrl;code=$null;kind='paste_code';codeReceived=$false;expiresAt=[datetimeoffset]::UtcNow.AddMinutes(15-$clock.Elapsed.TotalMinutes).ToString('o')}
                    $instruction=if($localUrl){'Sign in to Claude in your browser. HotPl8 finishes by itself.'}else{'Sign in to Claude in your browser, then paste the code it shows.'}
                    Set-Hotpl8OnboardingPhase $Directory $Operation 'awaiting_sign_in' ($reason+$instruction+' If the page says a paid plan is required, cancel setup or use an account with a Claude subscription.')
                }elseif($localUrl -and $Operation.handoff -and -not $Operation.handoff.localUrl -and -not $codeSent){
                    $Operation.handoff|Add-Member NoteProperty localUrl $localUrl -Force
                    Save-Hotpl8Onboarding $Directory $Operation
                }
                if($exited){break}
                if($Operation.handoff -and -not $codeSent -and (Test-Path -LiteralPath $codePath)){
                    $code=[IO.File]::ReadAllText($codePath).Trim();Remove-Item -LiteralPath $codePath -Force
                    $proc.StandardInput.WriteLine($code);$proc.StandardInput.Flush();$code=$null;$codeSent=$true
                    $Operation.handoff.codeReceived=$true
                    Set-Hotpl8OnboardingPhase $Directory $Operation 'awaiting_sign_in' 'Code received. Finishing sign-in.'
                }
                # A finished browser sign-in must not wait on the open code prompt.
                # Identity is still verified below through `claude auth status`.
                if((Test-Path -LiteralPath $credentials) -and (Get-Item -LiteralPath $credentials).LastWriteTimeUtc -ne $stamp){
                    if($null -eq $signedInAt){$signedInAt=$clock.Elapsed.TotalSeconds}elseif($clock.Elapsed.TotalSeconds-$signedInAt -ge 5){break}
                }
                Start-Sleep -Milliseconds 100
            }
            if($proc.HasExited -and $proc.ExitCode -ne 0 -and $codeSent -and $starts -lt 3 -and $clock.Elapsed.TotalMinutes -lt 15){Stop-Hotpl8Process $proc;continue}
            break
        }
        if(($proc.HasExited -and $proc.ExitCode -ne 0) -or (-not $proc.HasExited -and $null -eq $signedInAt)){throw 'Native sign-in did not complete.'}
        $captured=Add-Hotpl8NativeClaudeAccount $Directory $Operation
        if($Operation.phase -eq 'failed'){return $null}
        if(-not $captured){throw 'Native sign-in did not complete.'}
        return $captured
    }finally{
        Stop-Hotpl8Process $proc
        if($native){foreach($name in @('hotpl8-sign-in.cmd','hotpl8-sign-in','sign-in.link')){$leftover=Join-Path $native $name;if(Test-Path -LiteralPath $leftover){Remove-Item -LiteralPath $leftover -Force -ErrorAction SilentlyContinue}}}
    }
}
function Register-Hotpl8OnboardingCodex([string]$Directory,$Operation) {
    $path=Join-Path $Directory 'policy.json';$hash=(Get-FileHash $path).Hash
    $policy=Read-Hotpl8Json $path;Assert-Hotpl8Policy $policy
    $part=if($policy.schemaVersion -eq 3){$policy.providers.codex}else{$policy.codex}
    if(-not $part){
        $part=(Read-Hotpl8Json (Join-Path (Split-Path $PSScriptRoot -Parent) 'policy.example.json')).codex
        if($policy.schemaVersion -eq 3){$policy.providers|Add-Member NoteProperty codex $part}else{$policy|Add-Member NoteProperty codex $part}
    }
    $candidate=$Operation.selected
    $read=Read-CodexQuota $candidate.home '' (Get-CodexReadBudgetMs) -IdentityOnly
    if($read.status -ne 'ok' -or -not $read.identityKey -or -not $read.identityVerified -or -not $read.standardTransport -or ($read.modelProvider -and $read.modelProvider -ne 'openai')){throw 'Native subscription identity unavailable.'}
    # Compare identity without requiring any peer to have quota. Incomplete identity
    # verification retains the candidate home in the operation, outside usable capacity.
    foreach($registration in @(Get-Hotpl8ConfiguredProviders $policy|Where-Object driver -EQ 'codex-app-server')){
        foreach($peer in @($registration.policy.slots)){
            if([IO.Path]::GetFullPath($peer.home) -eq [IO.Path]::GetFullPath($candidate.home)){$candidate.slot=$peer.id;$candidate.provider=$registration.id;return}
            $identity=Read-CodexQuota $peer.home '' (Get-CodexReadBudgetMs) -IdentityOnly
            if($identity.status -ne 'ok' -or -not $identity.identityVerified){throw 'Existing identity pending verification.'}
            if($identity.identityKey -eq $read.identityKey){$candidate.slot=$peer.id;$candidate.provider=$registration.id;$candidate.enrolled=$true;return}
        }
    }
    if(-not $candidate.slot){$candidate.slot='account-'+$Operation.id.Substring(0,8)}
    $label=if($candidate.label){$candidate.label}else{'Codex '+(@($part.slots).Count+1)}
    $part.slots=@($part.slots)+@([pscustomobject]@{id=$candidate.slot;home=$candidate.home;label=$label})
    $part.prefer=@($part.prefer)+@($candidate.slot)
    if(Test-Hotpl8OnboardingCanceled $Directory $Operation){throw 'setup_canceled'}
    Save-Hotpl8Policy $Directory $policy $hash
    # A returning subscription gets its parked settings back; never fail a
    # completed enrollment over that.
    try{$null=Restore-Hotpl8ParkedAccount $Directory codex $candidate.slot $candidate.home ''}catch{}
}
function Complete-Hotpl8OnboardingAccount([string]$Directory,$Operation) {
    if(Test-Hotpl8OnboardingCanceled $Directory $Operation){return}
    $commitLock=$null;$reconnected=$false
    try{
        $commitLock=[IO.File]::Open((Join-Path $Directory 'onboarding/request.lock'),'OpenOrCreate','ReadWrite','None')
        if(Test-Hotpl8OnboardingCanceled $Directory $Operation){return}
    if($Operation.provider -eq 'codex'){Register-Hotpl8OnboardingCodex $Directory $Operation}
    else{
        $existing=@(Get-Hotpl8ClaudeRegistration $Directory $Operation.selected.slot)
        if($Operation.renew -and ($existing.Count -ne 1 -or $Operation.renewId -cne ('claude-'+$Operation.selected.slot))){
            Set-Hotpl8OnboardingPhase $Directory $Operation failed 'The selected account changed during sign-in. Check your accounts and try again.'
            return
        }
        if($existing.Count){$Operation.selected.enrolled=$true;$Operation.selected.provider=$existing[0].provider}
        # Signing in to an enrolled account that needed sign-in repairs it; it is
        # not a mistaken duplicate. cswap add has already replaced its credential.
        $before=@($Operation.candidates|Where-Object {$_.provider -eq 'claude' -and [string]$_.slot -eq [string]$Operation.selected.slot})
        # Renewing asked for exactly this: a new sign-in to an account already in HotPl8.
        $reconnected=[bool]($existing.Count -and ($Operation.renew -or ($before.Count -and $before[0].status -in @('relogin_required','no_credentials','authentication_required'))))
        if(-not $existing.Count){Add-Hotpl8RegisteredAccount $Directory claude $Operation.selected.slot '' $Operation.selected.label ''|Out-Null}
    }
    }finally{if($commitLock){$commitLock.Dispose()}}
    $Operation.result=[pscustomobject]@{enrolled=$true;slot=$Operation.selected.slot;provider=$Operation.selected.provider;alreadyPresent=[bool]($Operation.selected.enrolled -and $Operation.newAccount -and -not $reconnected);reconnected=[bool]$reconnected;observed=$false;status='checking_usage'}
    Save-Hotpl8Onboarding $Directory $Operation
    if($Operation.result.alreadyPresent){
        $Operation.result.status='already_present'
        Set-Hotpl8OnboardingPhase $Directory $Operation 'already_connected' 'This account is already connected. Sign in with another account to add a subscription.'
        return
    }
    # Ordinary observe-only refresh preserves provider backoff and never warms/switches.
    $shell=(Get-Process -Id $PID).Path
    $script=Join-Path (Split-Path $PSScriptRoot -Parent) 'hotpl8.ps1'
    $null=Invoke-Hotpl8Process $shell @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$script,'refresh','-StateDirectory',$Directory) 90000
    $snapshot=Read-Hotpl8Json (Join-Path $Directory 'status.json')
    $view=Get-Hotpl8ProviderView $snapshot (Read-Hotpl8Json (Join-Path $Directory 'policy.json')) $Operation.selected.provider
    # @() outside the if: a statement's output unrolls a one-row array, and Windows
    # PowerShell gives a lone object no Count, which left every addition pending.
    $rows=@(if($Operation.provider -eq 'codex'){$view.snapshot.providers.codex.slots|Where-Object id -EQ $Operation.selected.slot}else{$view.snapshot.slots|Where-Object slot -EQ $Operation.selected.slot})
    # When this sign-in ends, as the refresh just read it; null where nothing shows a date.
    if($rows.Count -eq 1 -and $rows[0].status -eq 'ok' -and (Test-Hotpl8FreshTimestamp $rows[0].observedAt)){
        if($rows[0].PSObject.Properties['signInEndsAt']){$Operation.result|Add-Member NoteProperty signInEndsAt $rows[0].signInEndsAt -Force}
        $Operation.result.observed=$true;$Operation.result.status='observed'
        if($Operation.result.alreadyPresent){Set-Hotpl8OnboardingPhase $Directory $Operation 'already_connected' 'This account is already connected. Sign in with another account to add a subscription.'}
        elseif($reconnected){Set-Hotpl8OnboardingPhase $Directory $Operation 'ready' 'Signed in again. Usage is available in HotPl8.'}
        else{Set-Hotpl8OnboardingPhase $Directory $Operation 'ready' 'Account connected. Usage is available in HotPl8.'}
    }else{
        $Operation.result.status='checking_usage'
        Set-Hotpl8OnboardingPhase $Directory $Operation 'pending' $(if($reconnected){'Signed in again. Usage is not available yet; retry or let scheduled collection update it.'}else{'Account connected. Usage is not available yet; retry or let scheduled collection update it.'})
    }
}
