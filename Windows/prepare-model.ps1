$ErrorActionPreference = 'Stop'
$archive = Join-Path ([IO.Path]::GetTempPath()) ("kehai-" + [guid]::NewGuid() + ".zip")
Invoke-WebRequest -Uri 'https://qaihub-public-assets.s3.us-west-2.amazonaws.com/qai-hub-models/models/mediapipe_selfie/releases/v0.69.0/mediapipe_selfie-onnx-float.zip' -OutFile $archive
if ((Get-FileHash $archive -Algorithm SHA256).Hash -ne 'e37ba47ad6b44f7aaa98c408303aedb3833ad635c6f779a1720aff1c1ba576fa') { throw 'Model checksum mismatch' }
Expand-Archive -LiteralPath $archive -DestinationPath "$archive.files"
$dest = Join-Path $PSScriptRoot Models
New-Item -ItemType Directory -Force -Path $dest | Out-Null
Copy-Item "$archive.files/mediapipe_selfie-onnx-float/mediapipe_selfie_onnx/mediapipe_selfie.*" $dest
