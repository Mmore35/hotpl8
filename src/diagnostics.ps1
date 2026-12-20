# What hotpl8 doctor says, in words, of the facts the compiled program gathers (rules.ps1).
# What a Codex provider keeps back, in words, of one row of Get-Hotpl8Allowance.
function Format-Hotpl8Allowance($Row) {
    $name=$Row.name;$cutoff=[math]::Max([double]$Row.short,[double]$Row.work)
    if($Row.state -eq 'none'){return}
    if($Row.state -eq 'using'){
        $name+': work accounts use their remaining allowance once every one is at or below '+$Row.emergency.enter+'%. Reserve accounts keep '+$Row.short+'% of a 5-hour window and '+$Row.reserve+'% of the week.'
        return
    }
    $name+' holds a work account at '+$Row.short+'% of its 5-hour allowance and '+$Row.work+'% of its week. Reserve accounts keep '+$Row.short+'% and '+$Row.reserve+'%.'
    if($Row.workInherited){'margin7dWork is not set, so work accounts use the weekly margin of '+$Row.reserve+'%.'}
    if($Row.workAccounts -eq 1){'There is one work account: below its margin, work waits for the reset.'}
    if($Row.gap){'Emergency use starts at '+$Row.emergency.enter+'%, below the '+$cutoff+'% margin, so a balance between them is held.'}
    if($Row.state -eq 'custom'){
        'Your critical settings ('+$(if($Row.emergency.enabled){'on'}else{'off'})+', enter '+$Row.emergency.enter+'%, exit '+$Row.emergency.exit+'%, floor '+$Row.emergency.floor+'%) are left as they are.'
        'To use the remaining allowance, review critical in policy.json: enterPercent '+$cutoff+' or more, a higher exitPercent and drainToZero true. See docs/capacity.md.'
    }
    if($Row.state -eq 'impossible'){'A margin of 100% leaves nothing to switch to emergency use. Lower it first.'}
}
function Format-Hotpl8Doctor($Report,$ParkCandidates=@(),$Allowance=@()) {
    # Human guidance is separate from the stable, allowlisted JSON contract.
    'HotPl8 ' + $Report.version + ' | PowerShell ' + $Report.runtime
    if (-not $Report.policyPresent) {
        'SETUP NEEDED: run hotpl8 setup to connect your first account.'
        return
    }
    if (-not $Report.policyValid) {
        'POLICY INVALID: check policy.json against docs/configuration.md. Your file was not changed.'
        return
    }
    'Mode: ' + $Report.mode
    if (-not $Report.claudeConfigured -and -not $Report.codexConfigured -and -not @($Report.providers.PSObject.Properties|Where-Object {$_.Value.configured}).Count) {
        'NO ACCOUNTS: run hotpl8 setup, or ask your agent to add an account.'
        'HotPl8 reuses a native sign-in or opens provider login, then reads usage.'
        return
    }
    $dependenciesReady = $true
    if ($Report.codexConfigured) {
        if ($Report.codexFound) { 'Codex: enrolled; native CLI found.' }
        else {
            'CODEX MISSING: run hotpl8 setup -Provider codex to prepare the integration.'
            $dependenciesReady = $false
        }
    }
    if ($Report.claudeConfigured) {
        if ($Report.cswapFound) { 'Claude: configured; cswap found (experimental adapter).' }
        else {
            'CSWAP MISSING: run hotpl8 setup -Provider claude to prepare the integration.'
            $dependenciesReady = $false
        }
    }
    foreach($entry in $Report.providers.PSObject.Properties){
        if($entry.Name -in @('claude','codex') -or -not $entry.Value.configured){continue}
        $name=(Get-Hotpl8ProviderDefinition $entry.Name).name
        if($entry.Value.installed){$name+': enrolled; native driver found.'}
        else{$name+': enrolled; native driver unavailable. See docs/install.md.';$dependenciesReady=$false}
    }
    if ($Report.collectorBusy) {
        'COLLECTOR BUSY: wait for the current collection; do not delete its lock.'
    } elseif ($dependenciesReady) {
        if ($null -eq $Report.snapshotAgeSeconds) {
            'NO READING: run hotpl8 refresh, then hotpl8.'
        } elseif (-not $Report.snapshotFresh) {
            'STALE READING: run hotpl8 refresh before relying on the dashboard.'
        } else {
            'Recent snapshot found. Run hotpl8 to view per-account status.'
        }
    }
    foreach($candidate in @($ParkCandidates|Where-Object {$_})){
        'PARK CANDIDATE: '+$candidate.label+' ('+$candidate.providerName+'), '+(Format-Hotpl8ParkReason $candidate)+'.'
    }
    if(@($ParkCandidates|Where-Object {$_}).Count){'Sign in again to keep an account, or run hotpl8 park to set it aside until it returns.'}
    foreach($row in @($Allowance|Where-Object {$_})){
        Format-Hotpl8Allowance $row
        if($row.state -eq 'offer'){'Run hotpl8 setup -Provider '+$row.provider+' to use the remaining allowance (work accounts go to 0% once all are at or below '+$row.proposed.enterPercent+'%), or keep the current limits.'}
    }
    if($Report.continue){
        'Automatic continue: '+$(if($Report.continue.enabled){'on'}else{'off'})+' | Claude hook '+$(if($Report.continue.hookPresent){'present'}else{'absent'})+' | last sent '+$(if($Report.continue.lastAt){$Report.continue.lastAt}else{'never'})
    }
    'Doctor is offline: native login and quota availability are checked by hotpl8 refresh.'
}
