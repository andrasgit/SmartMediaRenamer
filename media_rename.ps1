# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 Andras Kiszely
# Distributed WITHOUT ANY WARRANTY; see LICENSE for details.
# Version 1.0.0: Windows PowerShell 5.1 / PowerShell 7; uses exiftool.exe on PATH or in the local exiftool folder.
$configPath = Join-Path $PSScriptRoot 'config.json'
$useFallback = $null
$ErrorActionPreference = 'Stop'
$fmt = 'yyyy_MM_dd HH_mm_ss'
$culture = [Globalization.CultureInfo]::InvariantCulture
$start = (Get-Date).ToString($fmt,$culture)
$logDir = Join-Path $PSScriptRoot 'logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$logFile = Join-Path $logDir "$start.log"
while ($true) {
    try { $stream = [IO.File]::Open($logFile,[IO.FileMode]::CreateNew); $stream.Dispose(); break }
    catch [IO.IOException] { if (-not [IO.File]::Exists($logFile)) { throw }; $logFile = Join-Path $logDir "$start.$([guid]::NewGuid().ToString('N')).log" }
}
function Log([string]$message) { Write-Host $message; [IO.File]::AppendAllText($logFile,$message+[Environment]::NewLine,[Text.UTF8Encoding]::new($false)) }
function Usage { Log 'Usage: media_rename.ps1 [INPUT [OUTPUT [FINAL [DUPLICATES]]]] [-DryRun]'; Log 'Named options: -Input -Output -Final -FinalImages -FinalVideo -Duplicates -DryRun -Help (double hyphens also accepted).'; Log 'Options: -Config FILE (alias -PathList FILE) -UseFallback true|false'; Log 'All roots must exist. Named options override positional paths.'; Log "Config: $configPath" }
Log "START: $start"; Log "LOG: $logFile"
$dry = $false; $pos = @(); $named = @{}; $keys = @('input','output','final','duplicates')
try {
    for ($i=0; $i -lt $args.Count; $i++) {
        $a = [string]$args[$i]
        if ($a -match '^--?(help|h)$') { Usage; exit 0 }
        if ($a -match '^--?dry-?run$') { $dry=$true; continue }
        if ($a -match '^--?use-?fallback$') {
            $i++; if ($i -ge $args.Count) { throw 'Missing value for -UseFallback (true or false)' }
            $v=[string]$args[$i]; if ($v -notmatch '^(true|false)$') { throw "Invalid -UseFallback value: $v (expected true or false)" }
            $useFallback=($v -ieq 'true'); continue
        }
        if ($a -match '^--?(config|path-?list)$') {
            $i++; if ($i -ge $args.Count -or -not $args[$i] -or $args[$i] -like '-*') { throw 'Missing pathlist' }
            $configPath=[string]$args[$i]; continue
        }
        if ($a -match '^--?(input|output|final|final-?images|final-?video|duplicates)$') {
            $key=$Matches[1].ToLowerInvariant().Replace('-',''); $i++
            if ($i -ge $args.Count -or -not $args[$i] -or $args[$i] -like '-*') { throw "Missing path for $a" }
            $named[$key]=[string]$args[$i]; continue
        }
        if ($a.StartsWith('-')) { throw "Unknown option: $a" }; $pos += $a
    }
    if ($pos.Count -gt 4) { throw 'Too many positional paths' }
    $configPath=(Get-Item -LiteralPath $configPath -ErrorAction Stop).FullName
    $cfg=Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    if ($cfg.useFallback -isnot [bool] -or $cfg.pathRules -isnot [array]) { throw 'Invalid fallback or rules' }
    if ($null -eq $useFallback) { $useFallback=$cfg.useFallback }
    $rootKeys=@('input','output','finalImages','duplicates','finalVideo')
    $defaults=@{}
    foreach ($key in $rootKeys) { $v=$cfg.paths.windows.$key; if ($v -isnot [string] -or [string]::IsNullOrWhiteSpace($v) -or $v.Contains([char]0)) { throw "Invalid config root: $key" }; $defaults[$key]=$v }
    $cameras=[ordered]@{}; $qt=[ordered]@{}; $seen=@{}
    foreach ($rule in $cfg.pathRules) {
        if ($rule.keyword -isnot [string] -or $rule.keyword -notmatch '^[a-z0-9_.-]+$' -or $rule.model -isnot [string] -or $rule.model.Contains([char]0) -or $rule.quicktime -isnot [string] -or $rule.quicktime -cnotin @('','utc','local')) { throw 'Invalid path rule' }
        $key=$rule.keyword.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { throw "Duplicate keyword: $key" }; $seen[$key]=$true
        if ($rule.model) { $cameras[$key]=$rule.model }
        if ($rule.quicktime) { $qt[$key]=[int]($rule.quicktime -ceq 'utc') }
    }
    Log "CONFIG: $configPath"; Log "USE_FALLBACK: $([int]$useFallback)"
    $roots=@{}
    foreach ($key in $rootKeys) {
        $p=$defaults[$key]
        if ($key -in @('finalImages','finalVideo')) {
            if ($pos.Count -gt 2) { $p=$pos[2] }
            if ($named.ContainsKey('final')) { $p=$named['final'] }
        } else {
            $i=[array]::IndexOf($keys,$key)
            if ($i -lt $pos.Count) { $p=$pos[$i] }
        }
        if ($named.ContainsKey($key)) { $p=$named[$key] }
        $item=Get-Item -LiteralPath $p -Force
        if (-not $item.PSIsContainer -or $item.PSProvider.Name -ne 'FileSystem') { throw "Invalid directory: $p" }
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse-point root not supported: $p" }
        if ($item.FullName.TrimEnd('\') -ieq [IO.Path]::GetPathRoot($item.FullName).TrimEnd('\')) { throw "Filesystem root not allowed: $p" }
        $roots[$key]=$item.FullName.TrimEnd('\')
    }
    $source=$roots.input; $output=$roots.output; $duplicates=$roots.duplicates
    for ($i=0; $i -lt $rootKeys.Count; $i++) {
        for ($j=$i+1; $j -lt $rootKeys.Count; $j++) {
            $a=$roots[$rootKeys[$i]]; $b=$roots[$rootKeys[$j]]
            if ($rootKeys[$i] -eq 'finalImages' -and $rootKeys[$j] -eq 'finalVideo' -and $a -ieq $b) { continue }
            if ($a -ieq $b -or $a.StartsWith($b+'\',[StringComparison]::OrdinalIgnoreCase) -or $b.StartsWith($a+'\',[StringComparison]::OrdinalIgnoreCase)) { throw "Overlapping roots: $a / $b" }
        }
    }
    $exifCommand = Get-Command exiftool.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($exifCommand) {
        $exif = $exifCommand.Source
        Log "EXIFTOOL (PATH): $exif"
    } else {
        $exif = Join-Path (Join-Path $PSScriptRoot 'exiftool') 'exiftool.exe'
        if (-not (Test-Path -LiteralPath $exif -PathType Leaf)) {
            throw "ExifTool not found on PATH or at: $exif"
        }
        Log "EXIFTOOL (LOCAL): $exif"
    }
} catch { Log "ERROR: $_"; Usage; exit 2 }
foreach ($key in $rootKeys) { $tag=$key.ToUpperInvariant(); if ($key -eq 'finalImages') { $tag='FINAL_IMAGES' }; if ($key -eq 'finalVideo') { $tag='FINAL_VIDEO' }; Log "${tag}: $($roots[$key])" }
if ($dry) { Log 'MODE: DRY-RUN' } else { Log 'MODE: LIVE' }
function BuildFinalIndex($root,$kind) {
    Log "INDEX FINAL $kind`: $root"
    $index=[System.Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    $pending=[System.Collections.Generic.Stack[string]]::new(); $pending.Push($root)
    $count=0
    while ($pending.Count -gt 0) {
        $dir=$pending.Pop()
        foreach ($entry in (Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop)) {
            if ($entry.PSIsContainer) {
                if (-not ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $pending.Push($entry.FullName) }
            } else { $index[$entry.Name]=$entry.FullName; $count++ }
        }
    }
    Log "INDEX FINAL $kind`: $count entries"
    return ,$index
}
try {
    $finalImages=BuildFinalIndex $roots.finalImages 'images'
    $finalVideo=BuildFinalIndex $roots.finalVideo 'video'
} catch { Log "ERROR FINAL index: $_"; exit 1 }
$planned=[System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$images=@('.jpg','.jpeg','.png','.heic','.heif','.tif','.tiff','.webp','.gif','.bmp','.dng','.cr2','.cr3','.nef','.arw','.pef','.raf')
$videos=@('.mp4','.mov','.avi','.mkv','.mts','.m2ts','.3gp','.webm','.mpg','.mpeg','.wmv')
function ExifValue($file,$tag,$utc,$dateFormat) {
    $options=@('-api',"QuickTimeUTC=$utc",'-s3')
    if ($dateFormat) { $options+=@('-d','%Y_%m_%d %H_%M_%S') }
    $options+=@("-$tag",'--',$file)
    # ExifTool diagnostics are suppressed as in the Bash version.
    $old=$ErrorActionPreference; $ErrorActionPreference='Continue'
    try { $lines=@(& $exif @options 2>$null); if ($lines.Count) { return [string]$lines[0] } } finally { $ErrorActionPreference=$old }
}
function ParseStamp([string]$value) {
    $dt=[datetime]::MinValue
    if ([datetime]::TryParseExact($value,$fmt,$culture,[Globalization.DateTimeStyles]::None,[ref]$dt)) { return $dt }
}
function ReadDate($file,$tags,$type,$utc) {
    foreach ($tag in $tags) {
        $api=0; if ($type -eq 'video' -and $tag -in @('CreateDate','MediaCreateDate')) { $api=$utc }
        $raw=ExifValue $file $tag $api $true; $dt=ParseStamp $raw
        if ($null -ne $dt) { return $dt }
    }
    if (-not $useFallback) { throw "No usable metadata date: $file" }
    $item=Get-Item -LiteralPath $file -Force
    if ($item.CreationTimeUtc.Year -gt 1601) { return $item.CreationTime }
    Log "WARN: birth time unavailable, using mtime: $file"; return $item.LastWriteTime
}
function ModelFor($file) {
    $model=ExifValue $file 'Model' 1 $false
    if (-not $model -and $useFallback) { foreach ($key in $cameras.Keys) { if ($file -like "*$key*") { $model=$cameras[$key]; break } } }
    if (-not $model) { $model='UnknownCamera' }
    return ($model -replace '[\r\n]',' ' -replace '[\\/:*?<>|]','-' -replace '"','')
}
$label=(Get-Item -LiteralPath $output).Name
$processed=0; $skipped=0; $failed=0
try { $files=@(Get-ChildItem -LiteralPath $source -File -Recurse -Force -ErrorAction Stop) } catch { Log "ERROR enumeration: $_"; exit 1 }
foreach ($item in $files) {
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
    $file=$item.FullName; $name=$item.Name
    try {
        if ($item.Extension -in $images) { $type='images'; $prefix='IMG' }
        elseif ($item.Extension -in $videos) { $type='video'; $prefix='VID' }
        else { Log "SKIP unsupported: $file"; $skipped++; continue }
        $utc=1
        if ($type -eq 'video') {
            $matched=$false; foreach ($key in $qt.Keys) { if ($file -like "*$key*") { $utc=$qt[$key]; $matched=$true; break } }
            if (-not $matched) { Log "WARN: unknown video timezone policy (default=utc): $file" }
        }
        $fsdate=ReadDate $file @('DateTimeOriginal','CreateDate') $type $utc
        if ($fsdate.Year -lt 2000 -or $fsdate.Year -gt 2099) { Log "SKIP date outside 2000-2099: $file"; $skipped++; continue }
        $keep=$false
        if ($name -cmatch '^20\d{2}_\d{2}_\d{2} \d{2}_\d{2}_\d{2}_') { $keep=$null -ne (ParseStamp $name.Substring(0,19)) }
        if ($keep) { $newname=$name } else {
            $naming=ReadDate $file @('DateTimeOriginal','CreateDate','MediaCreateDate') $type $utc
            $model=ModelFor $file; $stamp=$naming.ToString($fmt,$culture)
            if ($name -notlike "20*" -or $name -like "*$prefix*") { $newname="${stamp}_${model}_${name}" } else { $newname="${stamp}_${model}_${prefix}_${name}" }
        }
        if ($newname -notmatch '^(20\d{2})_(\d{2})_(\d{2}) ') { Log "SKIP date outside 2000-2099 or invalid name: $file"; $skipped++; continue }
        $rel="$type\$($Matches[1])\$($Matches[2])_$($Matches[3])\$newname"
        $target=Join-Path $output $rel; $stamp=$fsdate.ToString($fmt,$culture)
        if ($dry) { Log "DRY-RUN TIMESTAMPS (atime, mtime): $file -> $stamp" }
        else {
            $local=[datetime]::SpecifyKind($fsdate,[DateTimeKind]::Unspecified)
            $utcDate=[TimeZoneInfo]::ConvertTimeToUtc($local,[TimeZoneInfo]::Local)
            [IO.File]::SetLastWriteTimeUtc($file,$utcDate); [IO.File]::SetLastAccessTimeUtc($file,$utcDate)
            $epoch=([DateTimeOffset]$utcDate).ToUnixTimeSeconds(); Log "TIMESTAMPS (atime, mtime): $file -> $stamp (epoch=$epoch)"
        }
        $index=$finalImages; if ($type -eq 'video') { $index=$finalVideo }
        $hit=$index.ContainsKey($newname)
        if ($hit) { Log "FINAL MATCH: $($index[$newname])" }
        if ((Test-Path -LiteralPath $target) -or $hit -or $planned.Contains($target)) {
            $n=2; do { $target=Join-Path $duplicates "${label}_$n\$rel"; $n++ } while ((Test-Path -LiteralPath $target) -or $planned.Contains($target))
            Log "COLLISION -> $target"
        }
        if ($dry) { [void]$planned.Add($target); Log "DRY-RUN MOVE: $file -> $target" } else {
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target)) | Out-Null
            [IO.File]::Move($file,$target)
            if (Test-Path -LiteralPath $file) { throw "Source remains after move: $file" }
            Log "MOVED: $target"
        }
        $processed++
    } catch { Log "ERROR: $file : $_"; $failed++ }
}
Log "SUMMARY processed=$processed skipped=$skipped failed=$failed dry_run=$([int]$dry)"
if ($failed) { exit 1 }; exit 0
