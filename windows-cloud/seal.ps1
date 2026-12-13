#requires -Version 5.1
# Dot-source this file. The sealed format matches the supplied seal.ps1 and ci.sh.
# IV (16 bytes) || AES-256-CBC/PKCS7 ciphertext || HMAC-SHA256(IV || ciphertext).
# The AES key is decoded from the first half of the hex string. The MAC uses
# the second half as 64 ASCII characters, preserving case for compatibility.
function New-SealKey {
    $ErrorActionPreference = 'Stop'
    $bytes = [byte[]]::new(64)
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
        return [BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
    } finally {
        $rng.Dispose()
        [Array]::Clear($bytes, 0, $bytes.Length)
    }
}

function Get-SealTag([byte[]]$Buffer, [int]$Count, [string]$KeyHex) {
    $key = [Text.Encoding]::ASCII.GetBytes($KeyHex.Substring(64))
    $hmac = [Security.Cryptography.HMACSHA256]::new($key)
    try {
        return ,$hmac.ComputeHash($Buffer, 0, $Count)
    } finally {
        $hmac.Dispose()
        [Array]::Clear($key, 0, $key.Length)
    }
}

function New-SealCipher([string]$KeyHex) {
    $key = [byte[]]::new(32)
    $aes = [Security.Cryptography.Aes]::Create()
    try {
        for ($i = 0; $i -lt 32; $i++) {
            $key[$i] = [Convert]::ToByte($KeyHex.Substring(2 * $i, 2), 16)
        }
        $aes.Mode = [Security.Cryptography.CipherMode]::CBC
        $aes.Padding = [Security.Cryptography.PaddingMode]::PKCS7
        $aes.Key = $key
        return $aes
    } catch {
        $aes.Dispose()
        throw
    } finally {
        [Array]::Clear($key, 0, $key.Length)
    }
}

function Protect-SealBytes([byte[]]$Data, [string]$KeyHex) {
    $ErrorActionPreference = 'Stop'
    if ($null -eq $Data) { throw 'Missing input.' }
    if (![regex]::IsMatch($KeyHex, '\A[0-9A-Fa-f]{128}\z')) { throw 'Invalid seal key.' }
    $aes = New-SealCipher $KeyHex
    try {
        $aes.GenerateIV()
        $encryptor = $aes.CreateEncryptor()
        try { $cipher = $encryptor.TransformFinalBlock($Data, 0, $Data.Length) }
        finally { $encryptor.Dispose() }
        $body = 16 + $cipher.Length
        $sealed = [byte[]]::new($body + 32)
        [Array]::Copy($aes.IV, 0, $sealed, 0, 16)
        [Array]::Copy($cipher, 0, $sealed, 16, $cipher.Length)
        $tag = Get-SealTag $sealed $body $KeyHex
        [Array]::Copy($tag, 0, $sealed, $body, 32)
        return ,$sealed
    } finally { $aes.Dispose() }
}

function Unprotect-SealBytes([byte[]]$Data, [string]$KeyHex) {
    $ErrorActionPreference = 'Stop'
    if (![regex]::IsMatch($KeyHex, '\A[0-9A-Fa-f]{128}\z')) { throw 'Invalid seal key.' }
    if ($null -eq $Data -or $Data.Length -lt 64 -or $Data.Length % 16 -ne 0) {
        throw 'Invalid sealed data length.'
    }
    $body = $Data.Length - 32
    $tag = Get-SealTag $Data $body $KeyHex
    # Compare all 32 bytes before decrypting. No early return on a differing byte.
    $diff = 0
    for ($i = 0; $i -lt 32; $i++) {
        $diff = $diff -bor ($tag[$i] -bxor $Data[$body + $i])
    }
    if ($diff -ne 0) { throw 'HMAC check failed: wrong key or damaged data.' }

    $aes = New-SealCipher $KeyHex
    try {
        $iv = [byte[]]::new(16)
        [Array]::Copy($Data, 0, $iv, 0, 16)
        $aes.IV = $iv
        $decryptor = $aes.CreateDecryptor()
        try { return ,$decryptor.TransformFinalBlock($Data, 16, $body - 16) }
        finally { $decryptor.Dispose() }
    } finally { $aes.Dispose() }
}
