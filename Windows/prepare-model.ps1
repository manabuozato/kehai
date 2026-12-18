$ErrorActionPreference = 'Stop'
$dest = Join-Path $PSScriptRoot Models
New-Item -ItemType Directory -Force -Path $dest | Out-Null
$file = Join-Path $dest 'pphumanseg.onnx'
if (-not (Test-Path -LiteralPath $file)) {
    Invoke-WebRequest -Uri 'https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/human_segmentation_pphumanseg/human_segmentation_pphumanseg_2023mar.onnx' -OutFile $file
}
if ((Get-FileHash $file -Algorithm SHA256).Hash -ne '552d8a984054e59b5d773d24b9b12022b22046ceb2bbc4c9aaeaceb36a9ddf24') { throw 'PP-HumanSeg checksum mismatch' }
