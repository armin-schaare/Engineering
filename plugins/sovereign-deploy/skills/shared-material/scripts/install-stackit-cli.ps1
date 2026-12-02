# Windows (PowerShell) - downloads the latest STACKIT CLI release and verifies SHA-256 checksum before extracting
$rel      = Invoke-RestMethod "https://api.github.com/repos/stackitcloud/stackit-cli/releases/latest"
$ver      = $rel.tag_name                          # e.g. "v0.64.0"
$verNum   = $ver.TrimStart('v')
$base     = "stackit-cli_${verNum}_windows_amd64"
$root     = "https://github.com/stackitcloud/stackit-cli/releases/download/$ver"
Invoke-WebRequest "$root/$base.zip"                           -OutFile "$env:TEMP\stackit.zip"
Invoke-WebRequest "$root/stackit-cli_${verNum}_checksums.txt" -OutFile "$env:TEMP\stackit-checksums.txt"
$expected = (Select-String -SimpleMatch "$base.zip" "$env:TEMP\stackit-checksums.txt").Line.Split()[0]
$actual   = (Get-FileHash "$env:TEMP\stackit.zip" -Algorithm SHA256).Hash.ToLower()
if ($actual -ne $expected) { throw "Checksum mismatch! expected=$expected actual=$actual" }
New-Item -ItemType Directory -Force "$env:USERPROFILE\bin" | Out-Null
Expand-Archive "$env:TEMP\stackit.zip" -DestinationPath "$env:USERPROFILE\bin" -Force
Write-Host "Installed to $env:USERPROFILE\bin - ensure this directory is in your PATH."
