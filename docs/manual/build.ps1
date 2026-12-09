param(
    [string]$Chrome = ""
)

$ErrorActionPreference = "Stop"

if (-not $Chrome) {
    $candidates = @(
        "C:\Program Files\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Microsoft\Edge\Application\msedge.exe"
    )
    $Chrome = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
}

if (-not $Chrome) {
    throw "Chrome/Edge not found. Pass -Chrome 'C:\...\chrome.exe'."
}

$src = Join-Path $PSScriptRoot "src"
$out = Join-Path $PSScriptRoot "pdf"
New-Item -ItemType Directory -Force -Path $out | Out-Null

$files = Get-ChildItem $src -Filter *.html |
    Where-Object { $_.Name -notlike "_*" } |
    Sort-Object Name

foreach ($file in $files) {
    $target = Join-Path $out ($file.BaseName + ".pdf")
    $profile = Join-Path ([System.IO.Path]::GetTempPath()) ("kipia-pdf-" + [guid]::NewGuid().ToString("N"))
    $url = ([uri]("file:///" + ($file.FullName -replace "\\", "/"))).AbsoluteUri

    $args = @(
        "--headless",
        "--disable-gpu",
        "--no-sandbox",
        "--user-data-dir=$profile",
        "--no-pdf-header-footer",
        "--print-to-pdf-no-header",
        "--print-to-pdf=$target",
        $url
    )

    $p = Start-Process -FilePath $Chrome -ArgumentList $args -Wait -PassThru -NoNewWindow
    if ($p.ExitCode -ne 0 -or -not (Test-Path $target)) {
        throw "Failed to build $($file.Name) (exit $($p.ExitCode))"
    }
    $size = [math]::Round((Get-Item $target).Length / 1KB)
    Write-Host ("{0} -> {1} ({2} KB)" -f $file.Name, (Split-Path $target -Leaf), $size)
}

Write-Host "Done: $out"
