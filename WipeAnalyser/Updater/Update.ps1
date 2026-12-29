# Wipe Analyser updater. Works with the PowerShell built into Windows.
# Downloads your raid logs from the official Warcraft Logs API and writes the WipeAnalyser_Data addon.
param([string]$BaseUrl = 'https://www.warcraftlogs.com', [string]$StateDir = '', [switch]$Auto)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Inv = [Globalization.CultureInfo]::InvariantCulture
$Utf8 = New-Object Text.UTF8Encoding($false)
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

# Settings and downloads live outside the addon folder, so addon updates never delete them.
if (-not $StateDir) { $StateDir = Join-Path $env:LOCALAPPDATA 'WipeAnalyser' }
$CacheDir = Join-Path $StateDir 'cache'
[void][IO.Directory]::CreateDirectory($CacheDir)
$DataDir = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'WipeAnalyser_Data'
$ConfigFile = Join-Path $StateDir 'config.json'
$script:Token = $null

$Mutex = New-Object Threading.Mutex($false, 'WipeAnalyserUpdater')
try { $free = $Mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $free = $true }
if (-not $free) { Write-Host 'The updater is already running.' -ForegroundColor Yellow; exit 0 }
if ($Auto) { try { [void](Start-Transcript -Path (Join-Path $StateDir 'auto.log') -Force) } catch { } }

function ConvertFrom-BigJson([string]$Text) {
    # The normal converter in Windows PowerShell 5 refuses replies over 2 MB.
    if ($PSVersionTable.PSVersion.Major -le 5) {
        Add-Type -AssemblyName System.Web.Extensions
        $s = New-Object Web.Script.Serialization.JavaScriptSerializer
        $s.MaxJsonLength = [int]::MaxValue
        $s.RecursionLimit = 200
        return $s.DeserializeObject($Text)
    }
    return ConvertFrom-Json $Text -AsHashtable
}

function Get-StatusCode($Err) {
    if ($Err.Exception.Response) { return [int]$Err.Exception.Response.StatusCode }
    return 0
}

function Get-Credentials {
    $file = Join-Path $StateDir 'client.txt'
    # The key that Devourer Compare already saved on this PC works here too.
    $other = Join-Path (Split-Path $StateDir -Parent) 'DevourerCompare\client.txt'
    if (-not (Test-Path $file) -and (Test-Path $other)) { $file = $other }
    if (Test-Path $file) {
        $lines = [IO.File]::ReadAllLines($file)
        return New-Object Management.Automation.PSCredential($lines[0], (ConvertTo-SecureString $lines[1]))
    }
    if ($Auto) { throw 'Run Update.bat once by hand to enter your Client ID and Secret.' }
    Write-Host ''
    Write-Host 'First-time setup: enter the client from https://www.warcraftlogs.com/api/clients' -ForegroundColor Cyan
    $id = (Read-Host 'Client ID').Trim()
    $secret = Read-Host 'Client Secret (stays hidden)' -AsSecureString
    # Encrypted by Windows, readable only by this Windows user.
    [IO.File]::WriteAllLines($file, [string[]]@($id, (ConvertFrom-SecureString $secret)))
    return New-Object Management.Automation.PSCredential($id, $secret)
}

function Connect-Wcl {
    $n = (Get-Credentials).GetNetworkCredential()
    $basic = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($n.UserName + ':' + $n.Password))
    try {
        $r = Invoke-RestMethod -Method Post -Uri "$BaseUrl/oauth/token" -Headers @{ Authorization = "Basic $basic" } -Body @{ grant_type = 'client_credentials' }
    } catch {
        $code = Get-StatusCode $_
        if ($code -eq 400 -or $code -eq 401) {
            throw 'Warcraft Logs did not accept the Client ID and Secret. Check them at https://www.warcraftlogs.com/api/clients, then delete client.txt in ' + $StateDir + ' (or in the DevourerCompare folder next to it) and run this again.'
        }
        throw
    }
    $script:Token = $r.access_token
}

function Wait-Quota([int]$Seconds) {
    $Seconds = [Math]::Max(30, $Seconds + 10)
    Write-Host ("  Hourly Warcraft Logs limit reached. Trying again at {0:HH:mm}. You can close this; progress is saved." -f (Get-Date).AddSeconds($Seconds)) -ForegroundColor Yellow
    Start-Sleep -Seconds $Seconds
}

function Invoke-Wcl([string]$Query) {
    $body = $Utf8.GetBytes((ConvertTo-Json @{ query = "{ rateLimitData { limitPerHour pointsSpentThisHour pointsResetIn } $Query }" } -Compress))
    for ($try = 1; ; $try++) {
        try {
            $resp = Invoke-WebRequest -UseBasicParsing -Method Post -Uri "$BaseUrl/api/v2/client" -ContentType 'application/json' -Headers @{ Authorization = "Bearer $($script:Token)" } -Body $body -TimeoutSec 120
        } catch {
            $code = Get-StatusCode $_
            if ($code -eq 429 -and $try -le 8) { Wait-Quota 600; continue }
            if ($try -ge 3 -or $code -eq 400 -or $code -eq 401 -or $code -eq 403) { throw }
            Start-Sleep -Seconds (3 * $try)
            continue
        }
        $json = ConvertFrom-BigJson ($Utf8.GetString($resp.RawContentStream.ToArray()))
        if (-not $json.data) {
            $msg = 'no data returned'
            if ($json.errors) { $msg = @($json.errors)[0].message }
            throw "Warcraft Logs answered: $msg"
        }
        $q = $json.data.rateLimitData
        if ($q -and ([double]$q.limitPerHour - [double]$q.pointsSpentThisHour) -lt 60) { Wait-Quota ([int]$q.pointsResetIn) }
        return $json.data
    }
}

function Read-Json([string]$Path) { return ConvertFrom-BigJson ([IO.File]::ReadAllText($Path, $Utf8)) }
function Num($v) { return ([double]$v).ToString('0.##', $Inv) }
function Str($v) { return '"' + ([string]$v).Replace('\', '\\').Replace('"', '\"').Replace("`r", '').Replace("`n", ' ') + '"' }
function LocalTime($ms) { return ([DateTime]'1970-01-01').AddMilliseconds([double]$ms).ToLocalTime() }

# A raid past midnight still belongs to the same night.
function Get-Night($ms) { return (LocalTime $ms).AddHours(-6).ToString('yyyy-MM-dd', $Inv) }
function Get-LastNights($Fights) { return @($Fights | ForEach-Object { $_.night } | Sort-Object -Unique -Descending | Select-Object -First $script:Nights) }

# Every raid log of the last days that has the user's character in it, newest first.
function Get-Reports {
    $found = @{}
    $guilds = @()
    for ($page = 1; $page -le 5; $page++) {
        $c = (Invoke-Wcl "characterData { character(id: $($Cfg.CharacterId)) { name guilds { id } recentReports(limit: 50, page: $page) { has_more_pages data { code title startTime endTime } } } }").characterData.character
        if (-not $c) { throw "Character $($Cfg.CharacterId) was not found." }
        $script:Char = $c.name
        $guilds = @($c.guilds | Where-Object { $_ } | ForEach-Object { $_.id })
        $old = $false
        foreach ($r in @($c.recentReports.data)) {
            if (-not $r) { continue }
            if ([double]$r.endTime -lt $Since) { $old = $true } else { $found[$r.code] = $r }
        }
        if ($old -or -not $c.recentReports.has_more_pages) { break }
    }
    # Guild logs too, in case a night without a kill is missing from the character's own list.
    foreach ($g in $guilds) {
        for ($page = 1; $page -le 3; $page++) {
            try { $l = (Invoke-Wcl "reportData { reports(guildID: $g, startTime: $(Num $Since), limit: 50, page: $page) { has_more_pages data { code title startTime endTime } } }").reportData.reports }
            catch { if ((Get-StatusCode $_) -in 401, 403) { throw }; break }
            foreach ($r in @($l.data)) { if ($r) { $found[$r.code] = $r } }
            if (-not $l.has_more_pages) { break }
        }
    }
    return @($found.Values | Sort-Object { -[double]$_.startTime })
}

# Fights, names and roles of one report. Read again only when the report has grown.
function Get-Meta($Report) {
    $p = Join-Path $CacheDir "$($Report.code).json"
    if (Test-Path $p) {
        $m = Read-Json $p
        if ([double]$m.reportEnd -ge [double]$Report.endTime -and $m.spells) { return $m }
    }
    $r = (Invoke-Wcl "reportData { report(code: `"$($Report.code)`") { startTime endTime phases { encounterID phases { id name isIntermission } } fights(killType: Encounters) { id encounterID name kill difficulty startTime endTime inProgress fightPercentage bossPercentage lastPhase friendlyPlayers } masterData { abilities { gameID name } actors(type: `"Player`") { id name subType } } } }").reportData.report
    if (-not $r) { throw 'this log is private or was deleted' }
    $me = @($r.masterData.actors | Where-Object { $_.name -eq $script:Char } | ForEach-Object { $_.id })
    $fights = @($r.fights | Where-Object {
        $f = $_
        $f -and -not $f.inProgress -and [int]$f.encounterID -gt 0 -and @(1, 3, 4, 5) -contains [int]$f.difficulty -and
        @(@($f.friendlyPlayers) | Where-Object { $me -contains $_ }).Count
    })
    $players = @{}
    foreach ($a in @($r.masterData.actors)) { if ($a) { $players["$($a.id)"] = @{ n = $a.name; c = $a.subType } } }
    # Only names from the mechanics list are kept, with every spell number that uses the name.
    $wanted = @{}
    foreach ($b in $script:Mech.Values) { foreach ($x in $b.Keys) { $wanted[$x] = 1 } }
    $ids = @{}
    foreach ($a in @($r.masterData.abilities)) { if ($a -and $a.name -and $wanted[$a.name]) { $ids["$([long]$a.gameID)"] = $a.name } }
    # Every spell number by name, newest first, for the tooltips in the game.
    $spells = @{}
    foreach ($a in @($r.masterData.abilities | Where-Object { $_ -and $_.name -and [long]$_.gameID -gt 100 } | Sort-Object { -[long]$_.gameID })) {
        if (-not $spells.ContainsKey($a.name)) { $spells[$a.name] = @() }
        $spells[$a.name] += [long]$a.gameID
    }
    $phases = @{}
    foreach ($e in @($r.phases)) { if ($e) { foreach ($x in @($e.phases)) { if ($x) { $phases["$($e.encounterID)_$($x.id)"] = $x.name } } } }
    $tanks = @()
    if ($fights.Count) {
        $list = @($fights | ForEach-Object { $_.id }) -join ','
        $d = (Invoke-Wcl "reportData { report(code: `"$($Report.code)`") { playerDetails(fightIDs: [$list]) } }").reportData.report.playerDetails
        if ($d.data) { $d = $d.data }
        if ($d.playerDetails) { $d = $d.playerDetails }
        $tanks = @(@($d.tanks) | Where-Object { $_ } | ForEach-Object { [int]$_.id })
    }
    $m = @{ code = $Report.code; reportStart = $r.startTime; reportEnd = $r.endTime; fights = $fights; players = $players; ids = $ids; phases = $phases; spells = $spells; tanks = $tanks }
    [IO.File]::WriteAllText($p, (ConvertTo-Json $m -Depth 8 -Compress), $Utf8)
    return $m
}

function Get-FightPath($Meta, $Fight) { return Join-Path $CacheDir "$($Meta.code)_$($Fight.id).json" }

# All events of some fights that use one of the given spells.
function Read-Events($Meta, $Fights, [string]$Type, [string]$Side, $Ids) {
    if (-not $Ids.Count) { return }
    $list = @($Fights | ForEach-Object { $_.id }) -join ','
    $from = ($Fights | ForEach-Object { [double]$_.startTime } | Measure-Object -Minimum).Minimum
    $to = ($Fights | ForEach-Object { [double]$_.endTime } | Measure-Object -Maximum).Maximum
    while ($true) {
        $e = (Invoke-Wcl "reportData { report(code: `"$($Meta.code)`") { events(dataType: $Type, hostilityType: $Side, fightIDs: [$list], startTime: $(Num $from), endTime: $(Num $to), filterExpression: `"ability.id IN ($($Ids -join ', '))`", limit: 10000) { data nextPageTimestamp } } }").reportData.report.events
        foreach ($x in @($e.data)) { if ($x) { $x } }
        if (-not $e.nextPageTimestamp -or [double]$e.nextPageTimestamp -le $from) { return }
        $from = [double]$e.nextPageTimestamp
    }
}

function Read-Fights($Meta, $Fights) {
    $list = @($Fights | ForEach-Object { $_.id }) -join ','
    $dead = @((Invoke-Wcl "reportData { report(code: `"$($Meta.code)`") { table(dataType: Deaths, fightIDs: [$list]) } }").reportData.report.table.data.entries)
    $hitIds = @{}; $castIds = @{}
    foreach ($f in $Fights) {
        $b = $script:Mech["$($f.encounterID)"]
        if (-not $b) { continue }
        foreach ($id in $Meta.ids.Keys) {
            $kind = $b[$Meta.ids[$id]]
            if ($kind -eq 'kick') { $castIds[$id] = 1 } elseif ($kind) { $hitIds[$id] = 1 }
        }
    }
    $hits = @(Read-Events $Meta $Fights 'DamageTaken' 'Friendlies' @($hitIds.Keys))
    $casts = @(Read-Events $Meta $Fights 'Casts' 'Enemies' @($castIds.Keys))
    foreach ($f in $Fights) {
        $t0 = [double]$f.startTime; $t1 = [double]$f.endTime
        $deaths = @(foreach ($e in $dead) {
            if (-not $e -or [double]$e.timestamp -lt $t0 -or [double]$e.timestamp -gt $t1 + 500) { continue }
            $by = if ($e.killingBlow -and $e.killingBlow.name) { $e.killingBlow.name } else { '' }
            $parts = @(@($e.damage.abilities) | Where-Object { $_ -and $_.name } | Group-Object { $_.name } | ForEach-Object {
                @{ n = $_.Name; a = ($_.Group | ForEach-Object { [double]$_.total } | Measure-Object -Sum).Sum }
            } | Sort-Object { -$_.a } | Select-Object -First 4)
            @{ t = ([double]$e.timestamp - $t0) / 1000; p = [int]$e.id; by = $by; w = [double]$e.deathWindow / 1000; ok = [double]$e.overkill; dmg = [double]$e.damage.total; heal = [double]$e.healing.total; parts = $parts }
        })
        # Several ticks of one mechanic within 3 seconds are one mistake.
        $b = $script:Mech["$($f.encounterID)"]
        $open = @{}
        $bad = New-Object Collections.ArrayList
        if ($b) {
            foreach ($e in @($hits | Sort-Object { [double]$_.timestamp })) {
                if ([int]$e.fight -ne [int]$f.id -or $e.type -ne 'damage' -or [int]$e.hitType -eq 10) { continue }
                $amount = [double]$e.amount + [double]$e.absorbed
                $name = $Meta.ids["$([long]$e.abilityGameID)"]
                $kind = $b[$name]
                if ($amount -le 0 -or -not $kind -or $kind -eq 'kick') { continue }
                $who = [int]$e.targetID
                if (-not $Meta.players["$who"]) { continue } # pets and guardians
                if ($kind -eq 'notank') { if (@($Meta.tanks) -contains $who) { continue }; $kind = 'avoid' }
                if ($kind -eq 'team') { $who = 0 }
                $key = "$who|$name"
                $t = ([double]$e.timestamp - $t0) / 1000
                if ($open[$key] -and $t - $open[$key].last -le 3) { $open[$key].last = $t; $open[$key].a += $amount; $open[$key].k++ }
                else { $open[$key] = @{ t = $t; last = $t; p = $who; n = $name; a = $amount; k = 1; kind = $kind }; [void]$bad.Add($open[$key]) }
            }
            foreach ($e in $casts) {
                if ([int]$e.fight -eq [int]$f.id -and $e.type -eq 'cast') {
                    $name = $Meta.ids["$([long]$e.abilityGameID)"]
                    if ($b[$name] -eq 'kick') { [void]$bad.Add(@{ t = ([double]$e.timestamp - $t0) / 1000; p = 0; n = $name; a = 0; k = 1; kind = 'kick' }) }
                }
            }
        }
        $out = @{ deaths = @($deaths | Sort-Object { $_.t }); bad = @($bad | Sort-Object { $_.t }) }
        [IO.File]::WriteAllText((Get-FightPath $Meta $f), (ConvertTo-Json $out -Depth 6 -Compress), $Utf8)
    }
}

function Get-FightLua($Meta, $f) {
    $s = Read-Json (Get-FightPath $Meta $f)
    $pct = if ($f.kill) { 0 } elseif ($null -ne $f.bossPercentage) { $f.bossPercentage } else { $f.fightPercentage }
    $phase = $Meta.phases["$($f.encounterID)_$($f.lastPhase)"]
    $start = LocalTime ([double]$Meta.reportStart + [double]$f.startTime)
    $night = Get-Night ([double]$Meta.reportStart + [double]$f.startTime)
    $o = "F{id=$($f.encounterID),name=$(Str $f.name),diff=$($f.difficulty),night=$(Str $night),at=$(Str $start.ToString('HH:mm', $Inv)),kill=$(if ($f.kill) { 'true' } else { 'false' }),dur=$(Num (([double]$f.endTime - [double]$f.startTime) / 1000)),pct=$(Num $pct)"
    if ($phase) { $o += ",phase=$(Str $phase)" }
    $o += ",code=$(Str $Meta.code),fight=$($f.id),who={"
    $idx = @{}; $n = 0
    foreach ($id in @($f.friendlyPlayers)) {
        $p = $Meta.players["$id"]
        if ($p) { $n++; $idx["$id"] = $n; $o += "{$(Str $p.n),$(Str $p.c)}," }
    }
    $o += '},deaths={'
    foreach ($d in @($s.deaths)) {
        if (-not $d -or -not $idx["$($d.p)"]) { continue }
        $o += "{t=$(Num $d.t),p=$($idx["$($d.p)"]),by=$(Str $d.by),w=$(Num $d.w),d=$(Num $d.dmg),h=$(Num $d.heal),x={"
        $script:NamesUsed[$d.by] = 1
        foreach ($x in @($d.parts)) { if ($x) { $script:NamesUsed[$x.n] = 1; $o += "{$(Str $x.n),$(Num ([Math]::Round([double]$x.a)))}," } }
        $o += '}},'
    }
    $o += '},bad={'
    foreach ($x in @($s.bad)) {
        if (-not $x) { continue }
        $p = if ($x.p) { $idx["$($x.p)"] } else { 0 }
        if ($null -ne $p) { $script:NamesUsed[$x.n] = 1; $o += "{t=$(Num $x.t),p=$p,n=$(Str $x.n),a=$(Num ([Math]::Round([double]$x.a))),k=$($x.k),v=$(Str $x.kind)}," }
    }
    return $o + '}}'
}

function Save-Data($Fights) {
    if (-not $Fights.Count) { return }
    $spells = @{}
    [void][IO.Directory]::CreateDirectory($DataDir)
    $toc = [IO.File]::ReadAllLines((Join-Path (Split-Path $PSScriptRoot -Parent) 'WipeAnalyser.toc'))[0]
    [IO.File]::WriteAllText((Join-Path $DataDir 'WipeAnalyser_Data.toc'), "$toc`n## Title: Wipe Analyser (log data)`n## Notes: Written by the Wipe Analyser updater.`n`nData.lua`n", $Utf8)
    $t = New-Object Text.StringBuilder
    [void]$t.Append("-- Generated by Updater\Update.bat. Do not edit.`nWipeAnalyserData={generated=$(Str (Get-Date).ToString('yyyy-MM-dd HH:mm', $Inv)),char=$(Str $script:Char),nights=$script:Nights,cutoff=$($Cfg.WipeCutoff),updater=$(Str (Join-Path $PSScriptRoot 'Update.bat')),seen={")
    # Which mechanics of the list really appear in the logs, so wrong names are noticed.
    $seen = @{}
    foreach ($x in $Fights) { foreach ($n in $x.meta.ids.Values) { if ($script:Mech["$($x.fight.encounterID)"] -and $script:Mech["$($x.fight.encounterID)"][$n]) { $seen["$($x.fight.encounterID)|$n"] = 1 } } }
    $bosses = @($Fights | ForEach-Object { "$($_.fight.encounterID)" } | Sort-Object -Unique)
    foreach ($b in $bosses) {
        if (-not $script:Mech[$b]) { continue }
        [void]$t.Append("[$b]={")
        foreach ($n in ($script:Mech[$b].Keys | Sort-Object)) { [void]$t.Append("{$(Str $n),$(Str $script:Mech[$b][$n]),$(if ($seen["$b|$n"]) { 'true' } else { 'false' })},") }
        [void]$t.Append('},')
    }
    [void]$t.Append("},fights={}}`nlocal L=WipeAnalyserData.fights`nlocal function F(f) L[#L+1]=f end`n")
    # Each pull is its own function, because Lua limits how much one function can hold.
    foreach ($x in $Fights) { 
        if (-not $x.lua) {
            $script:NamesUsed = @{}
            $x.lua = Get-FightLua $x.meta $x.fight
            $x.used = @($script:NamesUsed.Keys)
        }
        foreach ($n in $x.used + @($x.meta.ids.Values)) {
            if (-not $n -or -not $x.meta.spells[$n]) { continue }
            if (-not $spells.ContainsKey($n)) { $spells[$n] = @{} }
            foreach ($id in @($x.meta.spells[$n])) { $spells[$n]["$id"] = 1 }
        }
        [void]$t.Append("(function() $($x.lua) end)();`n")
    }
    [void]$t.Append("WipeAnalyserData.spells={`n")
    foreach ($n in ($spells.Keys | Sort-Object)) { [void]$t.Append("[$(Str $n)]={$(@($spells[$n].Keys | Sort-Object { -[long]$_ }) -join ',')},`n") }
    [void]$t.Append("}`n")
    [IO.File]::WriteAllText((Join-Path $DataDir 'Data.lua'), $t.ToString(), $Utf8)
}

try {
    if (-not (Test-Path $ConfigFile)) { Copy-Item (Join-Path $PSScriptRoot 'config.json') $ConfigFile }
    $Cfg = Read-Json $ConfigFile
    $script:Nights = if ([int]$Cfg.RaidNights -gt 0) { [int]$Cfg.RaidNights } else { 5 }
    $script:Mech = @{}
    $raw = Read-Json (Join-Path $PSScriptRoot 'Mechanics.json')
    $stamp = ''
    foreach ($boss in @($raw.Keys | Where-Object { $_ -match '^\d+$' } | Sort-Object)) {
        $script:Mech[$boss] = @{}
        foreach ($kind in @($raw[$boss].Keys | Sort-Object)) { foreach ($n in @($raw[$boss][$kind])) { $script:Mech[$boss][$n] = $kind; $stamp += "$boss$kind$n;" } }
    }
    # Pulls are read again when the mechanics list changes.
    $script:MechStamp = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($Utf8.GetBytes($stamp))).Substring(0, 23)
    $StampFile = Join-Path $StateDir 'mechanics.txt'
    if (-not (Test-Path $StampFile) -or [IO.File]::ReadAllText($StampFile) -ne $script:MechStamp) {
        Get-ChildItem $CacheDir -Filter '*.json' | Remove-Item
        [IO.File]::WriteAllText($StampFile, $script:MechStamp)
    }
    Connect-Wcl
    $Since = ([DateTime]::UtcNow.AddDays(-[int]$Cfg.Days) - [DateTime]'1970-01-01').TotalMilliseconds
    $reports = @(Get-Reports)
    Write-Host "Found $($reports.Count) logs of the last $($Cfg.Days) days with $($script:Char) or their guild" -ForegroundColor Cyan
    Write-Host "Keeping the last $script:Nights raid nights" -ForegroundColor Cyan
    $all = @()
    $used = @{}
    foreach ($rep in $reports) {
        # Logs from before the nights that are kept aren't needed.
        $last = @(Get-LastNights $all)
        if ($last.Count -ge $script:Nights -and (Get-Night $rep.endTime) -lt $last[-1]) { continue }
        $used[$rep.code] = 1
        Write-Host "`n$((LocalTime $rep.startTime).ToString('yyyy-MM-dd', $Inv))  $($rep.title)" -ForegroundColor White
        try {
            $meta = Get-Meta $rep
            # Two people often log the same raid, so a pull that is already there is left out.
            $new = @(foreach ($f in @($meta.fights)) {
                if (-not $f) { continue }
                $at = [double]$meta.reportStart + [double]$f.startTime
                $twin = @($all | Where-Object { $_.fight.encounterID -eq $f.encounterID -and $_.fight.difficulty -eq $f.difficulty -and [Math]::Abs($_.at - $at) -lt 20000 })
                if (-not $twin.Count) { @{ meta = $meta; fight = $f; at = $at; night = (Get-Night $at) } }
            })
            $last = @(Get-LastNights @($all + $new))
            $new = @($new | Where-Object { $last -contains $_.night })
            if (-not $new.Count) { Write-Host '  No new raid pulls with you in this log'; continue }
            $todo = @($new | ForEach-Object { $_.fight } | Where-Object { -not (Test-Path (Get-FightPath $meta $_)) })
            for ($i = 0; $i -lt $todo.Count; $i += 10) {
                Read-Fights $meta @($todo[$i..([Math]::Min($i + 10, $todo.Count) - 1)])
                Write-Host ("`r  Reading pulls: {0}/{1}   " -f [Math]::Min($i + 10, $todo.Count), $todo.Count) -NoNewline
            }
            if ($todo.Count) { Write-Host '' }
            $all = @(@($all | Where-Object { $last -contains $_.night }) + $new)
            Save-Data @($all | Sort-Object { -$_.at })
            Write-Host "  $($new.Count) pulls ready in the addon" -ForegroundColor Green
        } catch {
            $code = Get-StatusCode $_
            if ($code -eq 401 -or $code -eq 403 -or $code -eq 429) { throw }
            Write-Host "  Skipped: $($_.Exception.Message)" -ForegroundColor DarkYellow
        }
    }
    if (-not $all.Count) { Write-Host "`nNo raid pulls were found. Private logs can't be read." -ForegroundColor Yellow; exit 1 }
    # Downloads of older nights are deleted.
    Get-ChildItem $CacheDir -Filter '*.json' | Where-Object { -not $used[($_.BaseName -split '_')[0]] } | Remove-Item
    Write-Host "`nDone: $($all.Count) pulls from $(@(Get-LastNights $all).Count) raid nights. Click Load new logs in the addon, or type /reload`nFirst time? Restart WoW once instead." -ForegroundColor Green
} catch {
    Write-Host "`nStopped: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Finished logs are saved. Running the updater again continues from there.'
    exit 1
}
