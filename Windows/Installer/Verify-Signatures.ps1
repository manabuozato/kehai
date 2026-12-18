# Run on a clean test computer after installing the exact candidate MSI.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Msi,
    [Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{40}$')][string]$PublisherThumbprint
)
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:ProgramW6432 'Kehai wo kese'
$package = Get-Item -LiteralPath $Msi
if ($package.Extension -ne '.msi') { throw 'Expected an MSI' }
$own = @('KehaiSource.dll','kehai wo kese.exe','kehai wo kese.dll')
foreach ($name in $own) {
    if (!(Test-Path -LiteralPath (Join-Path $dir $name) -PathType Leaf)) { throw "Missing $name" }
}
$items = @($package) + @(Get-ChildItem -LiteralPath $dir -File -Recurse | Where-Object { $_.Extension -in '.dll','.exe' })
$bad = foreach ($f in $items) {
    $sig = Get-AuthenticodeSignature -LiteralPath $f.FullName
    $ours = $f.Name -in $own -or $f.FullName -eq $package.FullName
    if ($sig.Status -ne 'Valid' -or $sig.SignatureType -ne 'Authenticode' -or
        ($ours -and ($sig.SignerCertificate.Thumbprint -ne $PublisherThumbprint -or !$sig.TimeStamperCertificate))) {
        Write-Output "$($f.FullName) $($sig.Status) - check signer, embedded signature and timestamp"
    }
}
if ($bad) { throw ($bad -join [Environment]::NewLine) }
Get-FileHash -LiteralPath $package.FullName -Algorithm SHA256
Write-Output "Validated $($items.Count) signatures."
