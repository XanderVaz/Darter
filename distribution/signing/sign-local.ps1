<#
 Firma archivos de Windows desde tu PC con signtool.

 Modos:
   thumbprint  Certificado en el almacén de Windows o en un token USB (-Thumbprint "AB12...")
   azure       Azure Artifact Signing (necesita azure-metadata.json y el cliente instalado)
   selfsigned  Certificado AUTOFIRMADO solo para PROBAR el proceso (NO quita avisos de SmartScreen)

 Ejemplos:
   .\sign-local.ps1 -Mode selfsigned
   .\sign-local.ps1 -Mode thumbprint -Thumbprint "0123456789ABCDEF..." -Files build\windows\x64\runner\Release\darter.exe
   .\sign-local.ps1 -Mode azure -Files dist\Darter-1.0.1-windows-x64-setup.exe
#>
param(
  [Parameter(Mandatory = $true)][ValidateSet('thumbprint', 'azure', 'selfsigned')][string]$Mode,
  [string[]]$Files = @('build\windows\x64\runner\Release\darter.exe'),
  [string]$Thumbprint,
  [string]$MetadataJson = "$PSScriptRoot\azure-metadata.json",
  [string]$Timestamp = 'http://timestamp.digicert.com'
)
$ErrorActionPreference = 'Stop'

function Find-SignTool {
  $kits = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" -ErrorAction SilentlyContinue | Sort-Object FullName -Descending
  if ($kits) { return $kits[0].FullName }
  $c = Get-Command signtool.exe -ErrorAction SilentlyContinue
  if ($c) { return $c.Source }
  throw 'No se encontró signtool.exe. Instala el "Windows SDK" (componente "Signing Tools for Desktop Apps").'
}
$signtool = Find-SignTool
Write-Host "signtool: $signtool"

switch ($Mode) {
  'thumbprint' {
    if (-not $Thumbprint) { throw 'Falta -Thumbprint (la huella de tu certificado).' }
    $signArgs = @('sign', '/fd', 'SHA256', '/tr', $Timestamp, '/td', 'SHA256', '/sha1', $Thumbprint)
  }
  'azure' {
    $dlib = Get-ChildItem -Path "$env:LOCALAPPDATA\Microsoft", $env:ProgramFiles, ${env:ProgramFiles(x86)} -Recurse -Filter 'Azure.CodeSigning.Dlib.dll' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $dlib) { throw 'No se encontró Azure.CodeSigning.Dlib.dll. Instala: winget install -e --id Microsoft.Azure.ArtifactSigningClientTools' }
    if (-not (Test-Path $MetadataJson)) { throw "Falta $MetadataJson (copia azure-metadata.example.json como azure-metadata.json y complétalo)." }
    $signArgs = @('sign', '/fd', 'SHA256', '/tr', 'http://timestamp.acs.microsoft.com', '/td', 'SHA256', '/dlib', $dlib.FullName, '/dmdf', (Resolve-Path $MetadataJson).Path)
  }
  'selfsigned' {
    Write-Warning 'Certificado AUTOFIRMADO: solo sirve para probar el proceso en ESTE equipo. Los usuarios seguirán viendo avisos.'
    $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=Darter (PRUEBAS)' -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddMonths(6)
    $tmp = Join-Path $env:TEMP 'darter-test.cer'
    Export-Certificate -Cert $cert -FilePath $tmp | Out-Null
    Import-Certificate -FilePath $tmp -CertStoreLocation Cert:\CurrentUser\TrustedPublisher | Out-Null
    Import-Certificate -FilePath $tmp -CertStoreLocation Cert:\CurrentUser\Root | Out-Null   # Windows pedirá confirmación
    $signArgs = @('sign', '/fd', 'SHA256', '/tr', $Timestamp, '/td', 'SHA256', '/sha1', $cert.Thumbprint)
  }
}

foreach ($f in $Files) {
  if (-not (Test-Path $f)) { throw "No existe: $f" }
  Write-Host "`nFirmando $f ..."
  & $signtool @signArgs $f
  if ($LASTEXITCODE -ne 0) { throw "signtool falló con código $LASTEXITCODE" }
  $s = Get-AuthenticodeSignature $f
  Write-Host ("Estado: {0}   Firmante: {1}" -f $s.Status, $s.SignerCertificate.Subject)
}
Write-Host "`nListo. Para ver el «Subject» exacto que debes poner en kExpectedSigner:"
Write-Host "  (Get-AuthenticodeSignature '<archivo>').SignerCertificate.Subject"
