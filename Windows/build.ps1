#Requires -Version 5.1

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoDirectory = Split-Path -Parent $PSScriptRoot
$outputDirectory = Join-Path $repoDirectory 'dist'
$releaseName = 'Xiaoyouyu-Windows-x64.zip'
$buildDirectory = Join-Path $outputDirectory ('.build-windows-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($buildDirectory) | Out-Null

try {
    $project = Join-Path $PSScriptRoot 'Xiaoyouyu.csproj'
    $compiled = Join-Path $buildDirectory 'compiled'
    dotnet build $project --configuration Release --output $compiled
    if ($LASTEXITCODE -ne 0) {
        throw "Windows build failed with exit code $LASTEXITCODE."
    }

    $programName = 'Xiaoyouyu.exe'
    $program = Join-Path $compiled $programName
    $packageFiles = @($program, (Join-Path $repoDirectory 'LICENSE'))
    $programConfig = "$program.config"
    if (Test-Path -LiteralPath $programConfig -PathType Leaf) {
        $packageFiles += $programConfig
    }

    $archive = Join-Path $buildDirectory $releaseName
    Compress-Archive -LiteralPath $packageFiles -DestinationPath $archive

    $extracted = Join-Path $buildDirectory 'extracted'
    Expand-Archive -LiteralPath $archive -DestinationPath $extracted
    $testErrors = Join-Path $buildDirectory 'self-test.stderr'
    $testProcess = Start-Process -FilePath (Join-Path $extracted $programName) `
        -WorkingDirectory $extracted -ArgumentList '--self-test' `
        -RedirectStandardError $testErrors -Wait -PassThru
    if ($testProcess.ExitCode -ne 0) {
        $details = Get-Content -LiteralPath $testErrors -Raw
        throw "Windows self-test failed with exit code $($testProcess.ExitCode). $details"
    }

    $release = Join-Path $outputDirectory $releaseName
    Move-Item -LiteralPath $archive -Destination $release -Force
    Write-Output $release
} finally {
    Remove-Item -LiteralPath $buildDirectory -Recurse -Force
}
