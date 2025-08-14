<# 
.SYNOPSIS
    Fast recursive folder compare using checksums with optional heuristics and parallelism.

.DESCRIPTION
    Compares relative file sets, then for common files:
      - size check (always)
      - optional timestamp skip (size + LastWriteTime within tolerance)
      - optional fast fingerprint (head+tail bytes)
      - full hash comparison (SHA256 default; MD5 available)

    Parallel hashing available on PowerShell 7+.

.NOTES
    Use -Verbose to see detailed decisions per-file.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [ValidateScript({ Test-Path $_ -PathType Container })]
    [string]$Path1,

    [Parameter(Mandatory=$true)]
    [ValidateScript({ Test-Path $_ -PathType Container })]
    [string]$Path2,

    [ValidateSet('SHA1','SHA256','SHA384','SHA512','MD5')]
    [string]$Algorithm = 'SHA256',

    [string[]]$Include = @('*'),
    [string[]]$Exclude,

    # Heuristics
    [switch]$SkipHashIfTimestampMatches,
    [int]$TimestampToleranceSeconds = 2,
    [switch]$UseFingerprint,
    [int]$FingerprintBytes = 65536,
    [switch]$VerifyAfterFingerprint,  # if set, still do a full hash after matching fingerprint

    # Parallelism (PS 7+)
    [switch]$Parallel,
    [int]$Throttle = ([Environment]::ProcessorCount),

    [switch]$SetExitCode,
    [switch]$Quiet
)

# -------- helpers --------

function Normalize-Root {
    param([string]$p)
    $resolved = (Resolve-Path -LiteralPath $p).Path
    if (-not $resolved.EndsWith('\')) { $resolved += '\' }
    return $resolved
}

function Get-Relative {
    param([string]$full, [string]$root)
    ($full.Substring($root.Length)) -replace '\\','/'
}

function Normalize-Patterns {
    param([string[]]$patterns)
    if (-not $patterns) { return @() }
    return $patterns | ForEach-Object { $_ -replace '\\','/' }
}

function Matches-Patterns {
    param(
        [string]$rel,
        [string[]]$include,
        [string[]]$exclude
    )
    $inc = if ($include -and $include.Count) { $include } else { @('*') }
    $inIncluded = $false
    foreach ($pat in $inc) { if ($rel -like $pat) { $inIncluded = $true; break } }
    if (-not $inIncluded) { return $false }
    if ($exclude -and $exclude.Count) {
        foreach ($pat in $exclude) { if ($rel -like $pat) { return $false } }
    }
    return $true
}

# Fingerprint: head+tail compare; returns $true (equal), $false (diff), $null (couldn't fingerprint -> hash)
function Test-FingerprintEqual {
    param([string]$A, [string]$B, [int]$Bytes)

    try {
        $fsA = New-Object System.IO.FileStream($A, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read, 65536, [IO.FileOptions]::SequentialScan)
        $fsB = New-Object System.IO.FileStream($B, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read, 65536, [IO.FileOptions]::SequentialScan)
        try {
            $lenA = $fsA.Length; $lenB = $fsB.Length
            if ($lenA -ne $lenB) { return $false }

            $bytes = [Math]::Min([int64]$Bytes, $lenA) -as [int]

            # For small files, fingerprinting is not helpful; ask caller to hash
            if ($bytes -le 0 -or $lenA -lt ([int64]$Bytes * 2)) { return $null }

            $headA = New-Object byte[] $bytes
            $headB = New-Object byte[] $bytes
            [void]$fsA.Read($headA,0,$bytes)
            [void]$fsB.Read($headB,0,$bytes)

            if ($bytes -ne $headA.Length -or $bytes -ne $headB.Length) { return $null }

            $fsA.Position = $lenA - $bytes
            $fsB.Position = $lenB - $bytes
            $tailA = New-Object byte[] $bytes
            $tailB = New-Object byte[] $bytes
            [void]$fsA.Read($tailA,0,$bytes)
            [void]$fsB.Read($tailB,0,$bytes)

            for ($i=0; $i -lt $bytes; $i++) { if ($headA[$i] -ne $headB[$i]) { return $false } }
            for ($i=0; $i -lt $bytes; $i++) { if ($tailA[$i] -ne $tailB[$i]) { return $false } }
            return $true
        } finally {
            $fsA.Dispose(); $fsB.Dispose()
        }
    } catch {
        return $null
    }
}

# -------- gather & filter --------

$root1 = Normalize-Root $Path1
$root2 = Normalize-Root $Path2
$Include = Normalize-Patterns $Include
$Exclude = Normalize-Patterns $Exclude

$usingVerbose = $PSBoundParameters.ContainsKey('Verbose') -or $VerbosePreference -eq 'Continue'
Write-Verbose "Path1: $root1"
Write-Verbose "Path2: $root2"
Write-Verbose "Algorithm: $Algorithm"
Write-Verbose "Include: $($Include -join ', ')"
Write-Verbose "Exclude: $($Exclude -join ', ')"
Write-Verbose "Options: SkipHashIfTimestampMatches=$SkipHashIfTimestampMatches; Tolerance=$TimestampToleranceSeconds; UseFingerprint=$UseFingerprint; FingerprintBytes=$FingerprintBytes; VerifyAfterFingerprint=$VerifyAfterFingerprint; Parallel=$Parallel; Throttle=$Throttle"

$all1 = Get-ChildItem -LiteralPath $root1 -Recurse -File -Force | ForEach-Object {
    [pscustomobject]@{
        Rel  = Get-Relative $_.FullName $root1
        Full = $_.FullName
        Length = $_.Length
        LastWriteTimeUtc = $_.LastWriteTimeUtc
    }
}
$all2 = Get-ChildItem -LiteralPath $root2 -Recurse -File -Force | ForEach-Object {
    [pscustomobject]@{
        Rel  = Get-Relative $_.FullName $root2
        Full = $_.FullName
        Length = $_.Length
        LastWriteTimeUtc = $_.LastWriteTimeUtc
    }
}

$files1 = $all1 | Where-Object { Matches-Patterns -rel $_.Rel -include $Include -exclude $Exclude }
$files2 = $all2 | Where-Object { Matches-Patterns -rel $_.Rel -include $Include -exclude $Exclude }

# Maps (default PS hashtables are case-insensitive -> keeps original Rel forms)
$map1 = @{}; foreach ($f in $files1) { $map1[$f.Rel] = $f }
$map2 = @{}; foreach ($f in $files2) { $map2[$f.Rel] = $f }

# Set math via HashSet (OrdinalIgnoreCase)
$set1 = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$set2 = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($f in $files1) { [void]$set1.Add($f.Rel) }
foreach ($f in $files2) { [void]$set2.Add($f.Rel) }

$onlyIn1 = New-Object System.Collections.Generic.List[string]
$onlyIn2 = New-Object System.Collections.Generic.List[string]
$common  = New-Object System.Collections.Generic.List[string]

foreach ($k in $set1) { if (-not $set2.Contains($k)) { $onlyIn1.Add($k) } else { $common.Add($k) } }
foreach ($k in $set2) { if (-not $set1.Contains($k)) { $onlyIn2.Add($k) } }

$onlyIn1 = $onlyIn1 | Sort-Object
$onlyIn2 = $onlyIn2 | Sort-Object
$common  = $common  | Sort-Object

Write-Verbose "Files in Path1 (after filters): $($files1.Count)"
Write-Verbose "Files in Path2 (after filters): $($files2.Count)"
Write-Verbose "Common files: $($common.Count); OnlyIn1: $($onlyIn1.Count); OnlyIn2: $($onlyIn2.Count)"

# -------- worker --------

$worker = {
    param($k, $map1, $map2, $Algorithm,
          $SkipHashIfTimestampMatches, $TimestampToleranceSeconds,
          $UseFingerprint, $FingerprintBytes, $VerifyAfterFingerprint,
          $Quiet, $IsVerbose)

    if ($IsVerbose) { $VerbosePreference = 'Continue' }

    $f1 = $map1[$k]; $f2 = $map2[$k]
    Write-Verbose "Start: $($f1.Rel) size=$($f1.Length)"

    if ($f1.Length -ne $f2.Length) {
        if (-not $Quiet) { Write-Host "[DIFF] $($f1.Rel) - size differs" -ForegroundColor Yellow }
        return [pscustomobject]@{
            Equal=$false; Stage='SizeDiff';
            Diff=[pscustomobject]@{ RelPath=$f1.Rel; Reason="Size differs ($($f1.Length) vs $($f2.Length))"; Path1=$f1.Full; Path2=$f2.Full }
        }
    }

    if ($SkipHashIfTimestampMatches) {
        $dtDiff = [math]::Abs((New-TimeSpan -Start $f1.LastWriteTimeUtc -End $f2.LastWriteTimeUtc).TotalSeconds)
        if ($dtDiff -le $TimestampToleranceSeconds) {
            Write-Verbose "Timestamp skip: $($f1.Rel) dtDiff=$dtDiff s"
            if (-not $Quiet) { Write-Host "[SKIP] $($f1.Rel) - size+timestamp match" }
            return [pscustomobject]@{ Equal=$true; Stage='TimestampSkip' }
        } else {
            Write-Verbose "Timestamp differs: $($f1.Rel) dtDiff=$dtDiff s -> continue"
        }
    }

    $fpFallback = $false
    if ($UseFingerprint) {
        $fp = Test-FingerprintEqual -A $f1.Full -B $f2.Full -Bytes $FingerprintBytes
        if ($fp -eq $true) {
            Write-Verbose "Fingerprint equal: $($f1.Rel) bytes=$FingerprintBytes"
            if (-not $VerifyAfterFingerprint) {
                if (-not $Quiet) { Write-Host "[OK]   $($f1.Rel) - fingerprint match" }
                return [pscustomobject]@{ Equal=$true; Stage='Fingerprint' }
            } else {
                Write-Verbose "VerifyAfterFingerprint requested -> hashing"
            }
        } elseif ($fp -eq $false) {
            Write-Verbose "Fingerprint mismatch -> will confirm via hash: $($f1.Rel)"
            $fpFallback = $true
        } else {
            Write-Verbose "Fingerprint unavailable (small or IO) -> hashing: $($f1.Rel)"
        }
    }

    try {
        $h1 = Get-FileHash -LiteralPath $f1.Full -Algorithm $Algorithm
        $h2 = Get-FileHash -LiteralPath $f2.Full -Algorithm $Algorithm
        if ($h1.Hash -ne $h2.Hash) {
            if (-not $Quiet) { Write-Host "[DIFF] $($f1.Rel) - checksum differs" -ForegroundColor Yellow }
            return [pscustomobject]@{
                Equal=$false; Stage='HashDiff';
                Diff=[pscustomobject]@{
                    RelPath=$f1.Rel; Reason="Checksum differs ($Algorithm)"; Path1=$f1.Full; Path2=$f2.Full; Hash1=$h1.Hash; Hash2=$h2.Hash
                }
            }
        } else {
            if ($fpFallback) { Write-Verbose "Fingerprint said 'diff' but hash equal: $($f1.Rel) (fallback OK)" }
            if (-not $Quiet) {
                if ($UseFingerprint -and $VerifyAfterFingerprint) { Write-Host "[OK]   $($f1.Rel) - fingerprint+hash match" }
                else { Write-Host "[OK]   $($f1.Rel)" }
            }
            return [pscustomobject]@{ Equal=$true; Stage='Hash'; FpFallback=$fpFallback }
        }
    } catch {
        if (-not $Quiet) { Write-Host "[ERR]  $($f1.Rel) - $($_.Exception.Message)" -ForegroundColor Red }
        return [pscustomobject]@{
            Equal=$false; Stage='Error';
            Diff=[pscustomobject]@{
                RelPath=$f1.Rel; Reason="Hashing error: $($_.Exception.Message)"; Path1=$f1.Full; Path2=$f2.Full
            }
        }
    }
}

# -------- process --------

$stats = @{
    SkippedByTimestamp = 0
    FingerprintMatches = 0
    FingerprintFallbacks = 0
    HashEqual = 0
    SizeMismatches = 0
    HashMismatches = 0
    Errors = 0
}

$different = New-Object System.Collections.Generic.List[object]
$checked = 0

if ($Parallel -and $PSVersionTable.PSVersion.Major -ge 7) {
    $results = $common | ForEach-Object -Parallel {
        & $using:worker $_ $using:map1 $using:map2 $using:Algorithm `
            $using:SkipHashIfTimestampMatches $using:TimestampToleranceSeconds `
            $using:UseFingerprint $using:FingerprintBytes $using:VerifyAfterFingerprint `
            $using:Quiet $using:usingVerbose
    } -ThrottleLimit $Throttle

    foreach ($r in $results) {
        if ($r.Equal) {
            $checked++
            switch ($r.Stage) {
                'TimestampSkip' { $stats.SkippedByTimestamp++ }
                'Fingerprint'   { $stats.FingerprintMatches++ }
                'Hash'          { $stats.HashEqual++; if ($r.FpFallback) { $stats.FingerprintFallbacks++ } }
            }
        } else {
            switch ($r.Stage) {
                'SizeDiff' { $stats.SizeMismatches++ }
                'HashDiff' { $stats.HashMismatches++ }
                'Error'    { $stats.Errors++ }
            }
            $different.Add($r.Diff)
        }
    }
} else {
    $idx = 0; $total = $common.Count
    foreach ($k in $common) {
        $idx++
        Write-Progress -Activity "Processing files" -Status "$idx of $total" -PercentComplete ([int](($idx/$total)*100))
        $r = & $worker $k $map1 $map2 $Algorithm `
            $SkipHashIfTimestampMatches $TimestampToleranceSeconds `
            $UseFingerprint $FingerprintBytes $VerifyAfterFingerprint `
            $Quiet $usingVerbose

        if ($r.Equal) {
            $checked++
            switch ($r.Stage) {
                'TimestampSkip' { $stats.SkippedByTimestamp++ }
                'Fingerprint'   { $stats.FingerprintMatches++ }
                'Hash'          { $stats.HashEqual++; if ($r.FpFallback) { $stats.FingerprintFallbacks++ } }
            }
        } else {
            switch ($r.Stage) {
                'SizeDiff' { $stats.SizeMismatches++ }
                'HashDiff' { $stats.HashMismatches++ }
                'Error'    { $stats.Errors++ }
            }
            $different.Add($r.Diff)
        }
    }
    Write-Progress -Activity "Processing files" -Completed
}

# -------- result & summary --------

$result = [pscustomobject]@{
    Path1        = $root1
    Path2        = $root2
    Algorithm    = $Algorithm
    CheckedFiles = $checked
    OnlyInPath1  = $onlyIn1
    OnlyInPath2  = $onlyIn2
    Differences  = $different
    Equal        = ($onlyIn1.Count -eq 0 -and $onlyIn2.Count -eq 0 -and $different.Count -eq 0)
    Stats        = $stats
}

if ($onlyIn1.Count -gt 0) {
    Write-Host "`nOnly in Path1:" -ForegroundColor Cyan
    $onlyIn1 | ForEach-Object { Write-Host "  $_" }
}
if ($onlyIn2.Count -gt 0) {
    Write-Host "`nOnly in Path2:" -ForegroundColor Cyan
    $onlyIn2 | ForEach-Object { Write-Host "  $_" }
}
if ($different.Count -gt 0) {
    Write-Host "`nDifferences:" -ForegroundColor Cyan
    $different | ForEach-Object {
	if ($_.Hash1 -and $_.Hash2) {
	    Write-Host ("  {0} - {1}; {2} != {3}" -f $_.RelPath, $_.Reason, $_.Hash1, $_.Hash2)
	} else {
	    Write-Host ("  {0} - {1}" -f $_.RelPath, $_.Reason)
	}
    }
}

Write-Host "`nSummary:" -ForegroundColor Green
Write-Host ("  Checked common files: {0}" -f $checked)
Write-Host ("  Only in Path1:       {0}" -f $onlyIn1.Count)
Write-Host ("  Only in Path2:       {0}" -f $onlyIn2.Count)
Write-Host ("  Differences:         {0}" -f $different.Count)
Write-Host ("  Folders identical:   {0}" -f ($result.Equal))

Write-Host "`nDetail stats:" -ForegroundColor Green
Write-Host ("  Skipped by timestamp:    {0}" -f $stats.SkippedByTimestamp)
Write-Host ("  Fingerprint matches:     {0}" -f $stats.FingerprintMatches)
Write-Host ("  Fingerprint fallbacks:   {0}" -f $stats.FingerprintFallbacks)
Write-Host ("  Hash equals (no FP):     {0}" -f $stats.HashEqual)
Write-Host ("  Size mismatches:         {0}" -f $stats.SizeMismatches)
Write-Host ("  Hash mismatches:         {0}" -f $stats.HashMismatches)
Write-Host ("  Errors:                  {0}" -f $stats.Errors)

# Emit object for programmatic use
$result

if ($SetExitCode) { if ($result.Equal) { exit 0 } else { exit 1 } }

