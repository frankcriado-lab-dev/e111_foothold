<#
.SYNOPSIS
  Builds a test copy of a Foothold mission with the current Common Scripts and red fog-of-war switches on.

.DESCRIPTION
  Copies Missions\<mission>.miz to build\<mission>_RFW_TEST.miz (the original is never modified),
  replaces l10n/DEFAULT/zoneCommanderv2.lua and the mission's Foothold Config with the versions in
  Common Scripts\ (and l10n/DEFAULT/AIEN.lua when the mission has it), and sets the requested
  RedFogOfWar switches to true in that copy only.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\build-test-miz.ps1 -Mission PG
  powershell -ExecutionPolicy Bypass -File tools\build-test-miz.ps1 -Mission Normandy -Switches enabled,debugMarkers,detectedPlayers
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$Mission,                                  # part of the .miz file name, e.g. PG, Syria, Normandy
    [string[]]$Switches = @('enabled', 'debugMarkers'), # RedFogOfWar switches to turn on in the copy
    [string]$OutDir = 'build'
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

$root = Split-Path -Parent $PSScriptRoot
# With `powershell -File`, "-Switches a,b" arrives as one string: accept comma-separated values.
$Switches = @($Switches | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$known = 'enabled', 'detectedPlayers', 'detectedSams', 'detectedStrength', 'blurAienShooter',
    'blurKillEvidence', 'debugMarkers', 'externalExport', 'externalImport'
foreach ($s in $Switches) {
    if ($known -notcontains $s) { throw "Unknown switch '$s'. Valid: $($known -join ', ')" }
}

$matches_ = @(Get-ChildItem (Join-Path $root 'Missions') -Filter '*.miz' | Where-Object { $_.Name -like "*$Mission*" })
if ($matches_.Count -ne 1) {
    $names = (Get-ChildItem (Join-Path $root 'Missions') -Filter '*.miz').Name -join "`n  "
    throw "'$Mission' matches $($matches_.Count) missions. Use a unique part of one of:`n  $names"
}
$source = $matches_[0]

$outPath = Join-Path $root $OutDir
New-Item -ItemType Directory -Force $outPath | Out-Null
$target = Join-Path $outPath ($source.BaseName + '_RFW_TEST.miz')
Copy-Item $source.FullName $target -Force

$utf8 = New-Object System.Text.UTF8Encoding($false)
$zcText = [IO.File]::ReadAllText((Join-Path $root 'Common Scripts\zoneCommanderv2.lua'), $utf8)

$zip = [IO.Compression.ZipFile]::Open($target, [IO.Compression.ZipArchiveMode]::Update)
try {
    $configName = if ($zip.GetEntry('l10n/DEFAULT/Foothold Config WW2.lua')) { 'Foothold Config WW2.lua' } else { 'Foothold Config.lua' }
    $configText = [IO.File]::ReadAllText((Join-Path $root "Common Scripts\$configName"), $utf8)

    $begin = $configText.IndexOf('-- RED_FOG_OF_WAR_CONFIG_BEGIN')
    $end = $configText.IndexOf('-- RED_FOG_OF_WAR_CONFIG_END')
    if ($begin -lt 0 -or $end -lt $begin) { throw "RedFogOfWar block not found in $configName" }
    $block = $configText.Substring($begin, $end - $begin)
    foreach ($s in $Switches) {
        $pattern = "(?m)^(\s*$s\s*=\s*)false\b"
        if ($block -notmatch $pattern) { throw "Switch '$s' not found in $configName" }
        $block = [regex]::Replace($block, $pattern, '${1}true')
    }
    $configText = $configText.Substring(0, $begin) + $block + $configText.Substring($end)

    $replacements = @(@('l10n/DEFAULT/zoneCommanderv2.lua', $zcText), @("l10n/DEFAULT/$configName", $configText))
    if ($zip.GetEntry('l10n/DEFAULT/AIEN.lua')) {
        $aienText = [IO.File]::ReadAllText((Join-Path $root 'Common Scripts\AIEN.lua'), $utf8)
        $replacements += ,@('l10n/DEFAULT/AIEN.lua', $aienText)
    }
    else {
        Write-Host "Note: l10n/DEFAULT/AIEN.lua is not in $($source.Name); AIEN not replaced."
    }

    foreach ($pair in $replacements) {
        $existing = $zip.GetEntry($pair[0])
        if (-not $existing) { throw "$($pair[0]) is not in $($source.Name)" }
        $existing.Delete()
        $entry = $zip.CreateEntry($pair[0], [IO.Compression.CompressionLevel]::Optimal)
        $writer = New-Object IO.StreamWriter($entry.Open(), $utf8)
        try { $writer.Write($pair[1]) } finally { $writer.Dispose() }
    }
}
finally {
    $zip.Dispose()
}

Write-Host "Built: $target"
Write-Host "Config: $configName with RedFogOfWar switches on: $($Switches -join ', ')"
Write-Host "Copy it to Saved Games\DCS\Missions (or open it from build\) and run it in DCS."
Write-Host "If you use an external Missions\Saves\$configName, add the same RedFogOfWar table there too."
