<#
.SYNOPSIS
    Verify that every relative Markdown link points at a file that exists.

.DESCRIPTION
    Used by CI, and runnable locally:  ./ .github/scripts/Test-MarkdownLinks.ps1
    External links (http/https/mailto), in-page anchors, and links inside code
    fences or inline code are ignored. Exits with code 1 when a target is
    missing, so a broken link fails the build instead of rotting quietly.
#>
[CmdletBinding()]
param(
    [string]$Root = '.'
)

$ErrorActionPreference = 'Stop'
$rootPath = (Resolve-Path -Path $Root).Path
$files = Get-ChildItem -Path $rootPath -Recurse -Filter '*.md' -File |
    Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' }

$failures = New-Object System.Collections.Generic.List[string]
$checked = 0

foreach ($file in $files) {
    $lines = Get-Content -Path $file.FullName
    $inFence = $false
    $lineNumber = 0

    foreach ($line in $lines) {
        $lineNumber++

        if ($line -match '^\s*```') {
            $inFence = -not $inFence
            continue
        }
        if ($inFence) { continue }

        # Drop inline code so [text](code) inside backticks is not matched
        $scan = $line -replace '`[^`]*`', ''

        foreach ($match in [regex]::Matches($scan, '\[[^\]]*\]\(([^)]+)\)')) {
            $target = $match.Groups[1].Value.Trim()

            # skip external, anchors, and angle-bracket wrapped links
            if ($target -match '^[a-zA-Z][a-zA-Z0-9+.-]*:') { continue }
            if ($target.StartsWith('#')) { continue }
            if ($target -match '^<.*>$') { continue }
            if ($target -eq '') { continue }

            # strip anchor and query, decode URL escapes
            $path = $target.Split('#')[0].Split('?')[0]
            if ($path -eq '') { continue }
            try { $path = [uri]::UnescapeDataString($path) } catch { }

            if ($path.StartsWith('/')) {
                $resolved = Join-Path $rootPath $path.TrimStart('/')
            }
            else {
                $resolved = Join-Path $file.DirectoryName $path
            }

            $checked++
            if (-not (Test-Path -LiteralPath $resolved)) {
                $relative = $file.FullName.Substring($rootPath.Length).TrimStart('\', '/')
                $failures.Add("${relative}:${lineNumber}  ->  $target  (resolved: $resolved)")
                Write-Host "BROKEN  ${relative}:${lineNumber} -> $target" -ForegroundColor Red
            }
        }
    }
}

Write-Host ''
if ($failures.Count -gt 0) {
    Write-Host "$($failures.Count) broken link(s) out of $checked checked:" -ForegroundColor Red
    $failures | ForEach-Object { Write-Host "  $_" }
    exit 1
}

Write-Host "All $checked relative links resolve ($($files.Count) files)." -ForegroundColor Green
