#requires -Version 5.1
# Both endpoints use this file. The inner archive, including its purpose and
# repository/run identity, is authenticated before any entry is interpreted.
. (Join-Path $PSScriptRoot 'seal.ps1')
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

function New-SealedBundle([Collections.IDictionary]$Files, [string]$Context, [string]$KeyHex, [string]$Path) {
    $memory = [IO.MemoryStream]::new()
    try {
        $archive = [IO.Compression.ZipArchive]::new($memory, [IO.Compression.ZipArchiveMode]::Create, $true)
        try {
            $id = [Text.Encoding]::UTF8.GetBytes($Context)
            $stream = $archive.CreateEntry('context.txt').Open()
            try { $stream.Write($id, 0, $id.Length) } finally { $stream.Dispose() }
            foreach ($name in $Files.Keys) {
                $source = [IO.FileInfo]::new($Files[$name])
                if (!$source.Exists -or ($source.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw 'Missing or linked bundle input.'
                }
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $source.FullName, $name)
            }
        } finally { $archive.Dispose() }
        $cipher = Protect-SealBytes $memory.ToArray() $KeyHex
        [IO.File]::WriteAllBytes($Path, $cipher)
    } finally { $memory.Dispose() }
}

function Expand-SealedBundle([string]$Path, [string]$Context, [string]$KeyHex, [string]$Destination, [switch]$VerifyOnly) {
    $recipe = $Context -cmatch '\Arecipe:[1-9][0-9]*\z'
    $result = $Context -cmatch '\Aresult:[1-9][0-9]*:[1-9][0-9]*\z'
    if (!$recipe -and !$result -and $Context -cnotmatch '\Alog:[1-9][0-9]*:[1-9][0-9]*\z') {
        throw 'Invalid bundle context.'
    }
    $limit = if ($recipe) { 6MB } else { 256MB }
    $file = [IO.FileInfo]::new($Path)
    if (!$file.Exists -or $file.Length -gt $limit -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Missing, linked or oversized sealed file.'
    }
    $bytes = Unprotect-SealBytes ([IO.File]::ReadAllBytes($Path)) $KeyHex
    $memory = [IO.MemoryStream]::new($bytes, $false)
    try {
        $archive = [IO.Compression.ZipArchive]::new($memory, [IO.Compression.ZipArchiveMode]::Read)
        try {
            $identity = $archive.GetEntry('context.txt')
            if (!$identity -or $identity.Length -gt 128) { throw 'Missing bundle identity.' }
            $reader = [IO.StreamReader]::new($identity.Open())
            try {
                if ($reader.ReadToEnd() -cne $Context) { throw 'Wrong repository, run or artifact type.' }
            } finally { $reader.Dispose() }
            if ($VerifyOnly) { return }

            # Never extract arbitrary paths. Reject duplicates, unexpected files,
            # directories and traversal, then write only into a new directory.
            $expected = @('context.txt')
            if ($recipe) {
                $expected += @('build.ps1','Compile.ps1','Package.ps1','Sources.ps1','Toolchain.ps1',
                               'Verify.ps1','smoke.c','psl/CMakeLists.txt','windows-cloud/ci.ps1')
            } else {
                $expected += 'build.log'
                if ($result) {
                    $zips = @($archive.Entries | Where-Object {
                        $_.FullName -cmatch '\Acurl-windows-x86-[0-9]+(?:\.[0-9]+){1,3}-(?:msvc|llvm)(?:-with-exe)?\.zip\z'
                    })
                    if ($zips.Count -ne 1) { throw 'Wrong result package name or count.' }
                    $expected += @($zips[0].FullName, ($zips[0].FullName + '.sha256'))
                }
            }
            $total = [long]0
            if ($archive.Entries.Count -ne $expected.Count) { throw 'Unexpected bundle entries.' }
            foreach ($name in $expected) {
                $entry = $archive.GetEntry($name)
                if (!$entry -or $entry.Length -gt $limit) { throw 'Missing or oversized entry.' }
                $total += $entry.Length
                if ($total -gt $limit) { throw 'Bundle is too large.' }
            }
            if (Test-Path -LiteralPath $Destination) { throw 'Expected a fresh destination.' }
            [void][IO.Directory]::CreateDirectory($Destination)
            # ZIP timestamps are local wall time. A UTC runner may otherwise see
            # CMakeLists.txt hours in the future and repeatedly regenerate Ninja.
            # Use one runner timestamp for the temporary recipe, allowing for
            # two-second filesystem rounding. Preserve returned package metadata.
            if ($recipe) { $recipeTime = [DateTime]::UtcNow.AddSeconds(-2) }
            foreach ($name in $expected) {
                if ($name -eq 'context.txt') { continue }
                $dst = Join-Path $Destination $name
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dst))
                [IO.Compression.ZipFileExtensions]::ExtractToFile($archive.GetEntry($name), $dst, $false)
                if ($recipe) { [IO.File]::SetLastWriteTimeUtc($dst, $recipeTime) }
            }
        } finally { $archive.Dispose() }
    } finally { $memory.Dispose() }
}
