#!pwsh

function New-Password {
    <#
    .SYNOPSIS
      A password of Length lowercase hex characters from the system's
      cryptographic random number generator: four bits each, 128 at the default.
    #>
    param([int]$Length = 32)
    $alphabet = '0123456789abcdef'
    $characters = for ($i = 0; $i -lt $Length; $i++) {
        $alphabet[[System.Security.Cryptography.RandomNumberGenerator]::GetInt32($alphabet.Length)]
    }
    -join $characters
}
