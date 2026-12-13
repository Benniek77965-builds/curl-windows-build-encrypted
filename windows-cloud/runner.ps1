#requires -Version 5.1
# The public runner only emits phase names and fixed error codes. In particular,
# never send compiler output through the Actions command parser.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
$key = $env:CURL_BUILD_KEY
[Environment]::SetEnvironmentVariable('CURL_BUILD_KEY', [NullString]::Value, 'Process')
$phase = 'E1'
$code = 1
$work = $null
try {
    if ($key -cnotmatch '\A[0-9a-fA-F]{128}\z' -or !$key) { throw 'key' }
    $repoId = $env:GITHUB_REPOSITORY_ID
    $runId = $env:GITHUB_RUN_ID
    if (!$repoId -or !$runId -or $repoId -notmatch '\A[1-9][0-9]*\z' -or $runId -notmatch '\A[1-9][0-9]*\z') {
        throw 'identity'
    }
    . (Join-Path $PSScriptRoot 'bundle.ps1')
    $temp = $env:RUNNER_TEMP
    $sealed = Join-Path $temp 'curl-sealed'
    $dist = Join-Path $temp 'curl-dist'
    $logs = Join-Path $temp 'curl-logs'
    $build = Join-Path $temp 'c-x86'
    foreach ($path in @($sealed,$dist,$logs,$build)) {
        if (Test-Path -LiteralPath $path) { throw 'workspace' }
    }
    [void][IO.Directory]::CreateDirectory($sealed)
    $work = Join-Path $temp ('src-' + [Guid]::NewGuid().ToString('N').Substring(0,8))
    $log = Join-Path $logs 'build.log'
    $phase = 'E2'
    $payload = Join-Path (Split-Path -Parent $PSScriptRoot) 'payload.bin'
    if ($env:CURL_PAYLOAD_SHA256 -and
        (Get-FileHash -LiteralPath $payload -Algorithm SHA256).Hash -ine $env:CURL_PAYLOAD_SHA256) { throw 'revision' }
    Expand-SealedBundle $payload "recipe:$repoId" $key $work
    Write-Host 'Payload authenticated.'
    $phase = 'E3'
    $engine = if ($PSVersionTable.PSEdition -eq 'Desktop') { Join-Path $PSHOME 'powershell.exe' }
              else { (Get-Process -Id $PID).Path }
    $entry = Join-Path $work 'windows-cloud/ci.ps1'
    $stdout = Join-Path $work 'stdout.txt'
    $stderr = Join-Path $work 'stderr.txt'
    $child = Start-Process -FilePath $engine -NoNewWindow -Wait -PassThru -WorkingDirectory $work -ArgumentList @(
        '-NoLogo','-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',('"' + $entry + '"')
    ) -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    if ($child.ExitCode -ne 0) { throw 'build' }
    Write-Host 'Build and verification completed.'
    $phase = 'E4'
    $zips = @(Get-ChildItem -LiteralPath $dist -Filter 'curl-windows-x86-*.zip' -File)
    if ($zips.Count -ne 1) { throw 'package' }
    $zip = $zips[0]
    $files = [ordered]@{ 'build.log' = $log }
    $files[$zip.Name] = $zip.FullName
    $files[$zip.Name + '.sha256'] = $zip.FullName + '.sha256'
    New-SealedBundle $files "result:$($repoId):$runId" $key (Join-Path $sealed 'result.bin')
    Write-Host 'Result encrypted.'
    $code = 0
} catch {
    Write-Host "Build stopped ($phase)."
    if ($phase -in 'E3','E4') {
        try {
            if (![IO.File]::Exists($log)) {
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($log))
                [IO.File]::WriteAllText($log, "Stopped at $phase.")
            }
            if ([IO.File]::Exists($stderr)) {
                [IO.File]::AppendAllText($log, [Environment]::NewLine + [IO.File]::ReadAllText($stderr))
            }
            New-SealedBundle @{'build.log'=$log} "log:$($repoId):$runId" $key (Join-Path $sealed 'log.bin')
        } catch { Write-Host 'Log encryption failed (E5).' }
    }
} finally {
    $key = $null
    if ($work) {
        foreach ($path in @($work,$dist,$logs,$build)) {
            try {
                if ([IO.Directory]::Exists($path)) { [IO.Directory]::Delete($path, $true) }
            } catch { Write-Host 'Temporary cleanup incomplete (W1).' }
        }
    }
}
exit $code
