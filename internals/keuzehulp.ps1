#Requires -Version 5.1
<#
.SYNOPSIS
    Lokale AI Keuzehulp (Windows — werkt zonder Python)
.DESCRIPTION
    Scant je Windows-hardware, haalt de nieuwste models.json op (met lokale cache),
    en geeft per categorie een helder drietal modellen (Aanbevolen, Sneller, Maximale capaciteit/MoE).
#>

$ErrorActionPreference = "Stop"
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $OutputEncoding = [System.Text.Encoding]::UTF8
} catch {}

$BaseDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$ModelsFile = Join-Path $BaseDir "models.json"
$StateFile = Join-Path $HOME ".ai-keuzehulp-state.json"
$RemoteModelsUrl = "https://raw.githubusercontent.com/Jens-Berckmoes/lokale-ai-keuzehulp/main/internals/models.json"

$Categories = [ordered]@{
    "1" = @{ Key = "code";          Label = "Snelle & slimme code" }
    "2" = @{ Key = "intelligentie"; Label = "Algemene intelligentie, tekst & samenvatten" }
    "3" = @{ Key = "foto";          Label = "Beeldanalyse & screenshots (Vision)" }
    "4" = @{ Key = "voice";         Label = "Voice-to-Text & spraakworkflows" }
    "5" = @{ Key = "muziek";        Label = "Muziek & audio-generatie" }
}

function Get-MinMemoryGb($Model) {
    if ($null -ne $Model.min_memory_gb) { return [double]$Model.min_memory_gb }
    if ($null -ne $Model.min_vram_gb)   { return [double]$Model.min_vram_gb }
    return 0.0
}

function Load-ModelsConfig {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $resp = Invoke-WebRequest -Uri $RemoteModelsUrl -TimeoutSec 5 -UseBasicParsing
        $raw = $resp.Content
        if ($raw -is [byte[]]) {
            $raw = [System.Text.Encoding]::UTF8.GetString($raw)
        }
        $parsed = $raw | ConvertFrom-Json
        if ($null -ne $parsed.models) {
            [System.IO.File]::WriteAllText($ModelsFile, $raw, [System.Text.UTF8Encoding]::new($false))
            return $parsed
        }
    } catch {
        # Val stil terug op lokale cache als offline of URL onbereikbaar is
    }

    if (Test-Path $ModelsFile) {
        $localRaw = [System.IO.File]::ReadAllText($ModelsFile, [System.Text.Encoding]::UTF8)
        return ($localRaw | ConvertFrom-Json)
    }

    Write-Host "[Fout] Kon de modellijst niet ophalen via $RemoteModelsUrl en geen lokale cache gevonden op $ModelsFile." -ForegroundColor Red
    exit 1
}

function Load-State {
    if (Test-Path $StateFile) {
        try {
            $raw = [System.IO.File]::ReadAllText($StateFile, [System.Text.Encoding]::UTF8)
            $obj = $raw | ConvertFrom-Json
            $ht = @{}
            foreach ($p in $obj.PSObject.Properties) { $ht[$p.Name] = $p.Value }
            return $ht
        } catch {}
    }
    return @{}
}

function Save-State($State) {
    try {
        $json = $State | ConvertTo-Json -Depth 4
        [System.IO.File]::WriteAllText($StateFile, $json, [System.Text.UTF8Encoding]::new($false))
    } catch {}
}

function Scan-Hardware {
    $arch = $env:PROCESSOR_ARCHITECTURE
    if (-not $arch) { $arch = "x64" }
    $ramGb = 8.0
    $gpuName = "Geen aparte GPU gedetecteerd (CPU-modus)"
    $vramGb = 0.0
    $isDedicatedGpu = $false

    try {
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        if ($cs.TotalPhysicalMemory) {
            $ramGb = [math]::Round(($cs.TotalPhysicalMemory / 1GB), 1)
        }
    } catch {}

    # NVIDIA GPU check
    $nvCmd = Get-Command nvidia-smi -ErrorAction SilentlyContinue
    if ($nvCmd) {
        try {
            $nvOut = & nvidia-smi --query-gpu=name,memory.total --format=csv,noheader,nounits 2>$null
            if ($nvOut) {
                $firstLine = ($nvOut -split "`r?`n")[0]
                $parts = $firstLine -split ","
                if ($parts.Count -ge 2) {
                    $gpuName = $parts[0].Trim()
                    $mb = 0.0
                    if ([double]::TryParse($parts[1].Trim(), [ref]$mb)) {
                        $vramGb = [math]::Round($mb / 1024.0, 1)
                        if ($vramGb -ge 4.0) { $isDedicatedGpu = $true }
                    }
                }
            }
        } catch {}
    }

    # WMI GPU fallback
    if (-not $isDedicatedGpu) {
        try {
            $vc = Get-CimInstance Win32_VideoController -ErrorAction Stop | Select-Object -First 1
            if ($vc) {
                if ($vc.Name) { $gpuName = $vc.Name }
                if ($vc.AdapterRAM -and $vc.AdapterRAM -gt 0) {
                    $vramGb = [math]::Round(($vc.AdapterRAM / 1GB), 1)
                    if ($vramGb -ge 4.0) { $isDedicatedGpu = $true }
                }
            }
        } catch {}
    }

    $freeDiskGb = 0.0
    try {
        $driveName = (Split-Path -Qualifier $HOME).TrimEnd(":")
        $drive = Get-PSDrive -Name $driveName -ErrorAction Stop
        $freeDiskGb = [math]::Round(($drive.Free / 1GB), 1)
    } catch {}

    if ($isDedicatedGpu) {
        $budgetSpeedGb = [math]::Round($vramGb * 0.80, 1)
        $budgetIntelGb = [math]::Round($vramGb * 0.90, 1)
    } else {
        $budgetSpeedGb = [math]::Round($ramGb * 0.55, 1)
        $budgetIntelGb = [math]::Round($ramGb * 0.65, 1)
    }

    $hasOllama = $null -ne (Get-Command ollama -ErrorAction SilentlyContinue)

    return @{
        os               = "Windows ($arch)"
        ram_gb           = $ramGb
        gpu_name         = $gpuName
        vram_gb          = $vramGb
        is_dedicated_gpu = $isDedicatedGpu
        budget_speed_gb  = $budgetSpeedGb
        budget_intel_gb  = $budgetIntelGb
        free_disk_gb     = $freeDiskGb
        has_ollama       = $hasOllama
    }
}

function Sort-Models($Models, $Pref) {
    if ($Pref -eq "1") {
        return @($Models | Sort-Object -Property `
            @{ Expression = { [int]$_.speed_score }; Descending = $true }, `
            @{ Expression = { [int]$_.quality_score }; Descending = $true }, `
            @{ Expression = { Get-MinMemoryGb $_ }; Descending = $false })
    }
    return @($Models | Sort-Object -Property `
        @{ Expression = { [int]$_.quality_score }; Descending = $true }, `
        @{ Expression = { [int]$_.speed_score }; Descending = $true }, `
        @{ Expression = { Get-MinMemoryGb $_ }; Descending = $true })
}

function Select-RoleTrio($Matching, $Pref) {
    $trio = New-Object System.Collections.ArrayList
    $used = @{}

    if (-not $Matching -or $Matching.Count -eq 0) { return @() }

    # 1. Aanbevolen
    $recPool = @($Matching | Where-Object { $_.role_badge -eq "recommended" })
    $rec = if ($recPool.Count -gt 0) { (Sort-Models $recPool $Pref)[0] } else { (Sort-Models $Matching $Pref)[0] }
    [void]$trio.Add(@{ Role = "⭐ Aanbevolen"; Model = $rec })
    $used[$rec.id] = $true

    # 2. Sneller alternatief
    $remaining = @($Matching | Where-Object { -not $used.ContainsKey($_.id) })
    $fasterPool = @($remaining | Where-Object { $_.role_badge -eq "faster" })
    if ($fasterPool.Count -eq 0) {
        $recMem = Get-MinMemoryGb $rec
        $fasterPool = @($remaining | Where-Object { (Get-MinMemoryGb $_) -lt $recMem })
    }
    if ($fasterPool.Count -gt 0) {
        $faster = @($fasterPool | Sort-Object -Property `
            @{ Expression = { [int]$_.quality_score }; Descending = $true }, `
            @{ Expression = { [int]$_.speed_score }; Descending = $true }, `
            @{ Expression = { Get-MinMemoryGb $_ }; Descending = $false })[0]
        [void]$trio.Add(@{ Role = "⚡ Sneller alternatief"; Model = $faster })
        $used[$faster.id] = $true
    }

    # 3. Maximale capaciteit / MoE
    $remaining = @($Matching | Where-Object { -not $used.ContainsKey($_.id) })
    $heavyPool = @($remaining | Where-Object { $_.role_badge -eq "moe" -or $_.role_badge -eq "smarter" })
    if ($heavyPool.Count -eq 0) { $heavyPool = $remaining }
    if ($heavyPool.Count -gt 0) {
        $heavy = @($heavyPool | Sort-Object -Property `
            @{ Expression = { [int]$_.quality_score }; Descending = $true }, `
            @{ Expression = { if ($_.role_badge -eq "moe") { 1 } else { 0 } }; Descending = $true }, `
            @{ Expression = { [int]$_.speed_score }; Descending = $true }, `
            @{ Expression = { Get-MinMemoryGb $_ }; Descending = $true })[0]
        $badge = if ($heavy.role_badge -eq "moe") {
            "🧠 Maximale capaciteit (MoE)"
        } elseif ($heavy.role_badge -eq "smarter" -or (Get-MinMemoryGb $heavy) -gt (Get-MinMemoryGb $rec)) {
            "🧠 Maximale capaciteit"
        } else {
            "🔹 Alternatief"
        }
        [void]$trio.Add(@{ Role = $badge; Model = $heavy })
        $used[$heavy.id] = $true
    }

    # Aanvullen tot 3 indien mogelijk
    if ($trio.Count -lt 3) {
        $rest = Sort-Models @($Matching | Where-Object { -not $used.ContainsKey($_.id) }) $Pref
        foreach ($m in $rest) {
            [void]$trio.Add(@{ Role = "🔹 Alternatief"; Model = $m })
            $used[$m.id] = $true
            if ($trio.Count -ge 3) { break }
        }
    }

    return ,$trio.ToArray()
}

function Get-InstalledOllamaModels {
    $installed = @{}
    try {
        $lines = & ollama list 2>$null
        foreach ($line in ($lines | Select-Object -Skip 1)) {
            $trimmed = $line.Trim()
            if ($trimmed) {
                $name = ($trimmed -split "\s+")[0]
                if ($name) { $installed[$name] = $true }
            }
        }
    } catch {}
    return $installed
}

function Install-Model($Model, $State, $Config) {
    $tag = $Model.ollama_tag
    Write-Host ""
    Write-Host "Starten met downloaden van $($Model.name) ($tag)..."
    $tips = if ($Config.general_tips -and $Config.general_tips.Count -gt 0) { $Config.general_tips } else { @("Veel plezier met lokaal testen!") }
    $tip = $tips | Get-Random
    Write-Host "💡 Wist je dat? $tip"
    Write-Host ""

    & ollama pull $tag
    if ($LASTEXITCODE -eq 0) {
        Write-Host ""
        Write-Host "✅ Klaar! $($Model.name) is geïnstalleerd."
        Write-Host "💡 Pro-tip: $($Model.pro_tip)"
        Write-Host ""
        $State["active_model_tag"] = $tag
        $State["active_category"] = $Model.category
        $State["last_update_check"] = (Get-Date).ToString("s")
        Save-State $State

        $runNow = (Read-Host "Wil je het model nu direct starten in de terminal? (j/N)").Trim().ToLower()
        if ($runNow -eq "j") {
            Write-Host "Starten van $tag... (typ '/bye' om af te sluiten)"
            Write-Host ""
            & ollama run $tag
        } else {
            Write-Host "Prima! Je kunt het later altijd starten met: ollama run $tag"
            Write-Host ""
        }
    } else {
        Write-Host ""
        Write-Host "[Fout] Downloaden via Ollama is mislukt. Controleer of de Ollama-app draait." -ForegroundColor Red
    }
}

function Check-WeeklyUpdate($Config, $Hw, $State) {
    $installedTag = $State["active_model_tag"]
    $category = $State["active_category"]
    if (-not $installedTag -or -not $category) { return }

    $shouldCheck = $true
    if ($State["last_update_check"]) {
        try {
            $last = [datetime]::Parse($State["last_update_check"])
            if (((Get-Date) - $last).TotalDays -lt 7) { $shouldCheck = $false }
        } catch {}
    }
    if (-not $shouldCheck) { return }

    Write-Host ""
    Write-Host "--- Wekelijkse Update Check ---"
    $State["last_update_check"] = (Get-Date).ToString("s")
    Save-State $State

    $candidates = @($Config.models | Where-Object {
        $_.category -eq $category -and (Get-MinMemoryGb $_) -le $Hw.budget_intel_gb
    })
    if ($candidates.Count -eq 0) { return }

    $best = (Sort-Models $candidates "2")[0]
    if ($best.ollama_tag -ne $installedTag) {
        Write-Host "Er is een beter/nieuwer model beschikbaar voor jouw categorie ($category):"
        Write-Host "  Huidig model : $installedTag"
        Write-Host "  Nieuw model  : $($best.name) ($($best.ollama_tag))"
        $ans = (Read-Host "Wil je graag updaten? (j/N)").Trim().ToLower()
        if ($ans -eq "j") {
            $installedNow = Get-InstalledOllamaModels
            if ($installedNow.ContainsKey($installedTag)) {
                $delAns = (Read-Host "Wil je '$installedTag' eerst verwijderen om schijfruimte vrij te maken? (J/n)").Trim().ToLower()
                if ($delAns -ne "n") {
                    Write-Host "Verwijderen van $installedTag..."
                    & ollama rm $installedTag
                }
            }
            Install-Model $best $State $Config
        }
    } else {
        $ans = (Read-Host "Je hebt al het best passende model ($installedTag). Wil je controleren op een nieuwere versie ervan? (j/N)").Trim().ToLower()
        if ($ans -eq "j") {
            Install-Model $best $State $Config
        }
    }
}

# --- Hoofdprogramma ---
Write-Host ("=" * 64)
Write-Host "  LOKALE AI KEUZEHULP — Vind jouw ideale lokale model"
Write-Host ("=" * 64)

$config = Load-ModelsConfig
$state = Load-State
$hw = Scan-Hardware

Write-Host ""
Write-Host "[1] Hardware-scan voltooid:"
Write-Host "  • Systeem      : $($hw.os)"
Write-Host "  • RAM          : $($hw.ram_gb) GB"
if ($hw.vram_gb -gt 0) {
    Write-Host "  • GPU / Geheugen: $($hw.gpu_name) ($($hw.vram_gb) GB)"
} else {
    Write-Host "  • GPU          : $($hw.gpu_name)"
}
if ($hw.is_dedicated_gpu) {
    Write-Host "  • Model-budget : ~$($hw.budget_speed_gb) GB (snelheid, 80% VRAM) / ~$($hw.budget_intel_gb) GB (intelligentie, 90% VRAM)"
} else {
    Write-Host "  • Model-budget : ~$($hw.budget_speed_gb) GB (snelheid, 55% RAM) / ~$($hw.budget_intel_gb) GB (intelligentie, 65% RAM)"
}
Write-Host "  • Vrije opslag : $($hw.free_disk_gb) GB"

if (-not $hw.has_ollama) {
    Write-Host ""
    Write-Host "⚠️  Ollama is niet gevonden op deze pc." -ForegroundColor Yellow
    Write-Host "   Gelieve Ollama eerst te installeren via https://ollama.com/download alvorens verder te gaan."
    Write-Host "   Ga je toch verder, dan krijg je enkel modeladvies en worden er geen Ollama-commando's gegeven of uitgevoerd."
    $cont = (Read-Host "Toch doorgaan voor enkel modeladvies? (j/N)").Trim().ToLower()
    if ($cont -ne "j") {
        Write-Host ""
        Write-Host "Tot zo! Installeer eerst Ollama en start keuzehulp.ps1 daarna opnieuw."
        exit 0
    }
} else {
    Check-WeeklyUpdate $config $hw $state
}

Write-Host ""
Write-Host "[2] Waarvoor wil je het model vooral gebruiken?"
foreach ($k in $Categories.Keys) {
    Write-Host "  $k. $($Categories[$k].Label)"
}
$catChoice = (Read-Host "Kies een nummer (1-5) [standaard 1]").Trim()
if (-not $Categories.Contains($catChoice)) { $catChoice = "1" }
$categoryKey = $Categories[$catChoice].Key
$categoryLabel = $Categories[$catChoice].Label

Write-Host ""
Write-Host "[3] Wat vind je belangrijker?"
Write-Host "  1. Maximale snelheid (direct antwoord, budget max. ~$($hw.budget_speed_gb) GB)"
Write-Host "  2. Hoogste slimheid & kwaliteit (mag iets rustiger denken, budget max. ~$($hw.budget_intel_gb) GB)"
$pref = (Read-Host "Kies 1 of 2 [standaard 2]").Trim()
if ($pref -ne "1") { $pref = "2" }

$budgetGb = if ($pref -eq "1") { $hw.budget_speed_gb } else { $hw.budget_intel_gb }
$prefLabel = if ($pref -eq "1") { "Snelheid" } else { "Intelligentie" }

$matching = @($config.models | Where-Object {
    $_.category -eq $categoryKey -and (Get-MinMemoryGb $_) -le $budgetGb
})

if ($matching.Count -eq 0) {
    $allInCat = @($config.models | Where-Object { $_.category -eq $categoryKey } | Sort-Object -Property { Get-MinMemoryGb $_ })
    if ($allInCat.Count -gt 0) {
        $matching = @($allInCat[0])
    }
    Write-Host ""
    Write-Host "⚠️  Je geheugenbudget (~$budgetGb GB) is aan de krappe kant; hier is het lichtste beschikbare model:" -ForegroundColor Yellow
}

$trio = Select-RoleTrio $matching $pref

Write-Host ""
Write-Host "🏆 Top $($trio.Count) voor '$categoryLabel' — voorkeur: $prefLabel (max. ~$budgetGb GB):"
Write-Host ("-" * 64)

for ($i = 0; $i -lt $trio.Count; $i++) {
    $entry = $trio[$i]
    $m = $entry.Model
    $mem = Get-MinMemoryGb $m
    $why = if ($m.why_included) { $m.why_included } else { $m.summary }
    Write-Host "$($entry.Role) — #$($i + 1) $($m.name) (~$mem GB)"
    Write-Host "    Waarom deze : $why"
    Write-Host "    💡 Tip      : $($m.pro_tip)"
    if ($hw.has_ollama) {
        Write-Host "    Commando    : ollama pull $($m.ollama_tag)"
    }
    Write-Host ""
}

if ($hw.has_ollama -and $trio.Count -gt 0) {
    $pick = (Read-Host "Wil je er meteen eentje installeren? Kies 1-$($trio.Count) (of Enter om te stoppen)").Trim()
    $pickNum = 0
    if ([int]::TryParse($pick, [ref]$pickNum) -and $pickNum -ge 1 -and $pickNum -le $trio.Count) {
        Install-Model $trio[$pickNum - 1].Model $state $config
    }
} elseif (-not $hw.has_ollama) {
    Write-Host "ℹ️  Installeer Ollama via https://ollama.com/download en start keuzehulp.ps1 opnieuw om een model te downloaden."
}
