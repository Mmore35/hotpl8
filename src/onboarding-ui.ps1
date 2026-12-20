# Warming is the one automatic action that spends quota, so first-time setup asks instead
# of deciding. Asked only when it could take effect; any answer but yes leaves it off.
function Request-Hotpl8Warming([string]$Directory,[scriptblock]$Ask={param($question) Read-Host $question}) {
    $path=Join-Path $Directory 'policy.json';$hash=(Get-FileHash $path -Algorithm SHA256).Hash
    $policy=Read-Hotpl8Json $path
    $capable=@(Get-Hotpl8ProviderAccounts $policy|Where-Object {(Get-Hotpl8ProviderDefinition $_.provider).capabilities.warming}).Count
    if(-not $capable -or $policy.warm -eq $true -or -not (Get-Hotpl8Actions $policy $false).switching){return}
    'Warming sends a small message from an idle account now and then so its usage window starts early.'
    'Turn it on for one computer only.'
    if((& $Ask 'Turn warming on? [y/N]') -ne 'y'){return}
    $next=ConvertTo-Hotpl8PolicyV2 $policy
    $next|Add-Member NoteProperty warm $true -Force
    Save-Hotpl8Policy $Directory $next $hash
    'Warming is on. To turn it off, set warm to false in policy.json.'
}
# Spending the last of an allowance is the owner's choice too: setup asks, and only 1 changes
# the policy. The program says whether there is anything to ask and what the change is.
function Request-Hotpl8Allowance([string]$Directory,[string]$Provider,[scriptblock]$Ask={param($question) Read-Host $question}) {
    $path=Join-Path $Directory 'policy.json';$hash=(Get-FileHash $path -Algorithm SHA256).Hash
    $policy=Read-Hotpl8Json $path
    $row=@(Get-Hotpl8Allowance $policy|Where-Object {$_.provider -ceq $Provider})
    if($row.Count -ne 1){return}
    $row=$row[0]
    if($row.state -notin @('offer','custom','impossible')){return}
    Format-Hotpl8Allowance $row
    if($row.state -ne 'offer'){return}
    'Using the remaining allowance lets work accounts go to 0% once every one is at or below '+$row.proposed.enterPercent+'%. HotPl8 then reads usage every minute instead of every five.'
    'A turn started near empty can reach the provider limit before it finishes. Reserve accounts keep their limits.'
    '1  Use remaining allowance (recommended)'
    '2  Keep current limits'
    if((& $Ask 'Choose 1 or 2 [Enter keeps current limits]') -ne '1'){'Current limits kept.';return}
    $next=ConvertTo-Hotpl8PolicyV2 $policy
    $part=if($next.schemaVersion -eq 3){$next.providers.($row.provider)}else{$next.codex}
    $part|Add-Member NoteProperty critical $row.proposed -Force
    Save-Hotpl8Policy $Directory $next $hash
    $row.name+' now uses its remaining allowance. To undo, set critical.enabled to false in its settings in policy.json; the file as it was is policy.previous.json.'
}
# Revisiting setup for a connected provider offers this before any sign-in: choosing needs
# none. -Next is set only when it was asked: 'done', or 'connect' to go on to the sign-in.
function Show-Hotpl8AllowanceChoice([string]$Directory,[string]$Provider,[ref]$Next,[scriptblock]$Ask={param($question) Read-Host $question}) {
    $path=Join-Path $Directory 'policy.json'
    if(-not (Test-Path -LiteralPath $path)){return}
    if(-not @(Get-Hotpl8Allowance (Read-Hotpl8Json $path)|Where-Object {$_.provider -ceq $Provider -and $_.state -eq 'offer'}).Count){return}
    Request-Hotpl8Allowance $Directory $Provider $Ask
    if((& $Ask 'Connect or sign in to an account as well? [y/N]') -eq 'y'){$Next.Value='connect';return}
    'To add an account later, run hotpl8 add -Provider '+$Provider+'.'
    $Next.Value='done'
}
# Thin terminal client of the same durable operation used by local agents.
# -Renew signs in again to one account and hands back where it ended through -Outcome.
function Show-Hotpl8Onboarding([string]$Directory,[string]$Provider,[switch]$NewAccount,[switch]$AllowInstall,[switch]$Renew,[ref]$Outcome,[string]$RenewSlot,[switch]$AllowanceAsked) {
    # Each renewal is its own operation, so one left unfinished is never resumed for another account.
    $r=Invoke-Hotpl8Onboarding $Directory begin $(if($Renew){[guid]::NewGuid().ToString('N')}else{''}) $Provider $(if($Renew){'claude-'+$RenewSlot}else{''}) -NewAccount:$NewAccount -AllowInstall:$AllowInstall -Renew:$Renew
    $last='';$opened='';$retries=0
    if(-not $Renew){'Connect an account to HotPl8. Your existing sign-ins stay in place.'}
    try{
        while($true){
            if($r.message -ne $last){$r.message;$last=$r.message}
            switch($r.phase){
                'needs_provider'{
                    $answer=Read-Host '1 Claude / 2 ChatGPT (Codex) / Enter to finish later'
                    if(-not $answer){return}
                    $providerChoice=switch($answer){'1'{'claude'};'2'{'codex'};'claude'{'claude'};'codex'{'codex'}}
                    if(-not $providerChoice){continue}
                    $r=Invoke-Hotpl8Onboarding $Directory choose_provider $r.operationId $providerChoice;continue
                }
                'needs_account_choice'{
                    for($i=0;$i -lt $r.candidates.Count;$i++){[string]($i+1)+'. '+(ConvertTo-Hotpl8SafeText $r.candidates[$i].label)}
                    $answer=Read-Host 'Account number, N for another sign-in, or Enter to finish later'
                    if(-not $answer){return}
                    if($answer -eq 'n'){$r=Invoke-Hotpl8Onboarding $Directory sign_in $r.operationId;continue}
                    $number=0
                    if([int]::TryParse($answer,[ref]$number) -and $number -gt 0 -and $number -le $r.candidates.Count){$r=Invoke-Hotpl8Onboarding $Directory choose_account $r.operationId '' $r.candidates[$number-1].id}
                    continue
                }
                'needs_install_authorization'{
                    $answer=Read-Host 'Install these required tools for your user account? [Y/n]'
                    if($answer -and $answer -ne 'y'){return}
                    $r=Invoke-Hotpl8Onboarding $Directory install $r.operationId -AllowInstall;continue
                }
                'needs_sign_in'{
                    $r=Invoke-Hotpl8Onboarding $Directory sign_in $r.operationId;continue
                }
                'awaiting_sign_in'{
                    if($r.handoff.url -and $opened -ne $r.handoff.url){
                        $opened=$r.handoff.url
                        # localUrl returns to Claude's own listener on this machine and finishes by
                        # itself; url is the paste-code link, for another browser or device.
                        $link=if($r.handoff.localUrl){$r.handoff.localUrl}else{$opened}
                        # Opened from this foreground terminal so the page comes to the front.
                        if($r.handoff.localUrl){'Opening Claude sign-in in your browser. HotPl8 finishes by itself once you are signed in.'}else{'Sign in here: '+$opened}
                        if($r.handoff.code){'Provider code: '+$r.handoff.code}
                        try{
                            if($env:OS -eq 'Windows_NT'){Start-Process $link -ErrorAction Stop|Out-Null}
                            else{& /usr/bin/open $link;if($LASTEXITCODE -ne 0){throw 'Browser did not open.'}}
                        }catch{if($r.handoff.localUrl){'Open this link in your browser: '+$link}else{'Open the link above in your browser.'}}
                        if($r.handoff.localUrl){'Using another browser or device? Open this and paste the code: '+$opened}
                        elseif($r.handoff.kind -eq 'paste_code' -and 'submit_code' -in $r.nextActions -and -not [Console]::IsInputRedirected){'After signing in, copy the code the page shows, paste it here, and press Enter.'}
                    }
                    if('submit_code' -in $r.nextActions -and -not [Console]::IsInputRedirected){
                        if($r.handoff.localUrl){
                            # The sign-in finishes by itself, so a code is read only once typing starts.
                            $typing=$false;try{$typing=[Console]::KeyAvailable}catch{}
                            if(-not $typing){Start-Sleep -Milliseconds 500;$r=Invoke-Hotpl8Onboarding $Directory status $r.operationId;continue}
                        }
                        # Keep the terminal's own paste. Enter alone rechecks progress.
                        $entered=(Read-Host 'Code') -replace '\x1b?\[20[01]~',''
                        if($entered.Trim()){
                            try{$r=Invoke-Hotpl8Onboarding $Directory submit_code $r.operationId -Code $entered}catch{$_.Exception.Message}
                            continue
                        }
                        $r=Invoke-Hotpl8Onboarding $Directory status $r.operationId;continue
                    }
                }
                'already_connected'{
                    'Your browser used an account already in HotPl8. Choose another browser profile or a guest window for the next link.'
                    $answer=Read-Host 'Sign into a different account? [Y/n]'
                    if($answer -and $answer -ne 'y'){return}
                    $r=Invoke-Hotpl8Onboarding $Directory sign_in $r.operationId;continue
                }
                'ready'{
                    if($Renew){return}
                    if(-not $NewAccount -and -not [Console]::IsInputRedirected){try{Request-Hotpl8Warming $Directory}catch{$_.Exception.Message}}
                    if(-not $AllowanceAsked -and -not [Console]::IsInputRedirected){try{Request-Hotpl8Allowance $Directory $r.provider}catch{$_.Exception.Message}}
                    'Setup complete. Opening your account view.'
                    Exit-Hotpl8NativeDashboard ([IO.Path]::GetDirectoryName($PSScriptRoot)) 'watch' $Directory '' $false $false
                }
                'pending'{
                    # Signed in already; usage arrives with the next collection.
                    if($Renew -and $r.account){return}
                    if($retries -lt 2){
                        $retries++;'Retrying automatically. You can close setup and return later.'
                        Start-Sleep -Seconds 5
                        $r=Invoke-Hotpl8Onboarding $Directory retry $r.operationId;continue
                    }
                    $answer=Read-Host 'Press Enter to try again, or L to finish later'
                    if($answer -eq 'l'){return}
                    $r=Invoke-Hotpl8Onboarding $Directory retry $r.operationId;continue
                }
                'failed'{return}
                'canceled'{return}
            }
            Start-Sleep -Seconds 2
            $r=Invoke-Hotpl8Onboarding $Directory status $r.operationId
        }
    }finally{
        if($null -ne $Outcome){$Outcome.Value=$r}
        # Exiting the UI does not abandon a completed sign-in or kill another client's work.
        # A renewal's caller knows which account it was for, so it says how to try again.
        if(-not $Renew -and $r.phase -notin @('ready','canceled')){'Your progress is saved. Run hotpl8 '+$(if($NewAccount){'add'}else{'setup'})+' to continue.'}
    }
}

# Claude sign-ins end about a month after they are made. HotPl8 warns 7 days ahead
# (SIGN_IN_WARN_SECONDS in native/src/cswap.rs), and renew offers the same accounts.
function ConvertTo-Hotpl8SignInDate($Value) {
    if(-not $Value){return $null}
    if($Value -is [datetime]){return [datetimeoffset]$Value}
    $date=[datetimeoffset]::MinValue
    if([datetimeoffset]::TryParse([string]$Value,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeUniversal,[ref]$date)){return $date}
    return $null
}
# Only the foreground renewal command consults Claude Code. Its local sign-in
# date can explain a stale cswap copy but cannot establish quota or eligibility.
function Get-Hotpl8ActiveSignInEnd($Snapshot,[string]$Slot) {
    $active=@($Snapshot.slots|Where-Object {$_.active -and $_.registered -ne $false})
    if($active.Count -ne 1 -or ($Slot -and $Slot -ne [string]$active[0].slot)){return $null}
    $key=[string]$active[0].plan.identityKey
    if($key -notmatch '^[0-9a-f]{64}$'){return $null}
    try{
        $result=Invoke-Hotpl8NativeCapture (Get-Hotpl8ClaudeExecutable) @('auth','status','--json') $env:CLAUDE_CONFIG_DIR -TimeoutMs 5000 -PreserveProfileBindings
        if($result.exitCode -ne 0){return $null}
        $info=$result.output|ConvertFrom-Json -ErrorAction Stop
        if($info -is [array] -or $info.loggedIn -isnot [bool] -or -not $info.loggedIn -or $info.authMethod -ne 'claude.ai' -or $info.apiProvider -ne 'firstParty'){return $null}
        if(-not $info.email -or -not $info.orgId -or $info.storedClaudeAiLogin -isnot [bool] -or -not $info.storedClaudeAiLogin -or $info.storedLoginOrganizationUuid -ne $info.orgId){return $null}
        if((Get-Hotpl8Hash ([string]$info.email+'|'+[string]$info.orgId)) -ne $key){return $null}
        return ConvertTo-Hotpl8SignInDate $info.loginExpiresAt
    }catch{return $null}
}
function Get-Hotpl8RenewalTargets($Snapshot,[switch]$All,[string]$Slot,[datetimeoffset]$Now=[datetimeoffset]::UtcNow,$ActiveEnd) {
    foreach($row in @($Snapshot.slots|Where-Object {$_ -and $_.registered -ne $false})){
        $ends=if($row.active -and $ActiveEnd){$ActiveEnd}else{ConvertTo-Hotpl8SignInDate $row.signInEndsAt}
        $needs=[string]$row.status -in @('relogin_required','no_credentials','authentication_required')
        $due=$needs -or ($ends -and $ends -le $Now.AddDays(7))
        if($(if($Slot){[string]$row.slot -eq $Slot}else{$All -or $due})){
            [pscustomobject]@{slot=[string]$row.slot;label=[string]$row.label;active=[bool]$row.active;endsAt=$ends;due=[bool]$due;needsSignIn=$needs}
        }
    }
}
function Format-Hotpl8SignInDate($Date) {
    if(-not $Date){return ''}
    return $Date.ToLocalTime().ToString('MMM d, yyyy',[Globalization.CultureInfo]::InvariantCulture)
}
function Show-Hotpl8Renewal([string]$Directory,[switch]$All,[string]$Slot) {
    $snapshot=Read-Hotpl8Json (Join-Path $Directory 'status.json')
    if(-not $snapshot){'HotPl8 has not read your accounts yet. Run hotpl8 refresh, then hotpl8 renew.';return}
    $activeEnd=Get-Hotpl8ActiveSignInEnd $snapshot $Slot
    $now=[datetimeoffset]::UtcNow
    $targets=@(Get-Hotpl8RenewalTargets $snapshot -All:$All -Slot $Slot -ActiveEnd $activeEnd -Now $now)
    if(-not $targets.Count){
        if($Slot){'HotPl8 has no Claude account '+(ConvertTo-Hotpl8SafeText $Slot)+'.'}
        elseif(-not @($snapshot.slots|Where-Object {$_ -and $_.registered -ne $false}).Count){'No Claude accounts are connected. Run hotpl8 add -Provider claude.'}
        elseif($activeEnd){'No Claude sign-in is due within 7 days. Claude Code reports that the active sign-in ends '+(Format-Hotpl8SignInDate $activeEnd)+'.'}
        elseif(@($snapshot.slots|Where-Object {$_.active -and $_.registered -ne $false -and -not $_.signInEndsAt}).Count){'No known Claude sign-in is due. The active account has no visible end date. To renew it, run /login in Claude Code.'}
        else{'No Claude sign-in is due within 7 days. To sign in again anyway, run hotpl8 renew -All.'}
        return
    }
    foreach($target in $targets){
        # A label is optional (hotpl8 add -Label), so an account without one is named by its
        # slot, as the dashboard names it.
        $labeled=[bool]$target.label
        $name=if($labeled){ConvertTo-Hotpl8SafeText $target.label}else{'Slot '+(ConvertTo-Hotpl8SafeText $target.slot)}
        $ends=Format-Hotpl8SignInDate $target.endsAt
        if($target.active){
            if($activeEnd){'Claude Code reports that the sign-in for '+$name+' ends '+$ends+'.'}
            elseif($ends){'HotPl8 last recorded '+$ends+' as the sign-in end date for '+$name+'. Claude Code could not confirm that date.'}
            if($target.needsSignIn -and (-not $activeEnd -or $activeEnd -gt $now.AddDays(7))){
                'Claude Swap reports that '+$name+' needs sign-in. Its saved copy can be out of date. Check /usage in Claude Code before signing in again.'
                if(-not $Slot -and -not $All){
                    if(-not $activeEnd){'If Claude Code asks you to sign in, run /login there.'}
                    continue
                }
            }
            # HotPl8 renews the stored copy of an account. Claude Code is reading the live
            # sign-in of this one, and HotPl8's next switch saves that live sign-in over the
            # stored copy, so a renewal here would be lost.
            $name+' is the account Claude Code is using now, so renew it there: in Claude Code, run /login and sign in '+$(if($labeled){'as '+$name}else{'to that account'})+'.'
            continue
        }
        ''
        'Sign in again to '+$name+$(if($ends){' (its sign-in ends '+$ends+')'})+'. Use that account in the browser.'
        $outcome=$null
        Show-Hotpl8Onboarding $Directory claude -Renew -RenewSlot $target.slot -Outcome ([ref]$outcome)
        $account=if($outcome){$outcome.account}
        $retry='hotpl8 renew -Slot '+(ConvertTo-Hotpl8SafeText $target.slot)
        if(-not $account){
            'Not signed in again yet. Run '+$retry+' to try again.'
            if($outcome.phase -eq 'failed'){continue}
            return
        }
        if([string]$account.slot -ne $target.slot){
            'The browser signed in as a different account, so '+$name+' was not renewed. Run '+$retry+' and use that account in the browser.'
            continue
        }
        $newEnd=Format-Hotpl8SignInDate (ConvertTo-Hotpl8SignInDate $account.signInEndsAt)
        $name+' is signed in again.'+$(if($newEnd){' Its sign-in now ends '+$newEnd+'.'})
    }
}
