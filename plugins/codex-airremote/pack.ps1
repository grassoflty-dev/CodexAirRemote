param(
    [string] $Archive = (Join-Path $PSScriptRoot '..\..\.local\esptool-v5.4.0-windows-amd64.zip')
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$build = Join-Path $repo 'firmware\build'
$runtime = Join-Path $PSScriptRoot 'host\runtime'
$expected = 'b7f6b9dd301a210b31f4829118c909c84aae23107f9ca1fdc14ccf4d7384be2e'
if (!(Test-Path -LiteralPath $Archive))
{
    $url = 'https://github.com/espressif/esptool/releases/download/v5.4.0/esptool-v5.4.0-windows-amd64.zip'
    $null = New-Item -ItemType Directory -Path (Split-Path $Archive) -Force
    Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $Archive
}
if ((Get-FileHash -LiteralPath $Archive).Hash -ne $expected)
{
    throw 'esptool 压缩包校验失败。'
}
$description = Get-Content (Join-Path $build 'project_description.json') -Raw | ConvertFrom-Json
$layout = Get-Content (Join-Path $build 'flasher_args.json') -Raw | ConvertFrom-Json
if ($description.target -ne 'esp32c6' -or $layout.app.offset -ne '0x200000' -or
    $layout.'partition-table'.offset -ne '0x8000')
{
    throw '固件目标或分区布局错误。'
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
$null = New-Item -ItemType Directory -Path $runtime -Force
$package = [IO.Compression.ZipFile]::OpenRead((Resolve-Path $Archive).Path)
try
{
    $exe = @($package.Entries | Where-Object Name -eq 'esptool.exe')
    if ($exe.Count -ne 1)
    {
        throw '未找到唯一的 esptool.exe。'
    }
    [IO.Compression.ZipFileExtensions]::ExtractToFile($exe[0], (Join-Path $runtime 'esptool.exe'), $true)
    foreach ($notice in $package.Entries | Where-Object Name -Match '^(LICENSE|NOTICE|COPYING)')
    {
        [IO.Compression.ZipFileExtensions]::ExtractToFile($notice, (Join-Path $runtime $notice.Name), $true)
    }
}
finally
{
    $package.Dispose()
}
$files = @(
    'windows\host\thread_bridge.ps1'
    'windows\host\ble_device.ps1'
    'windows\host\AirRemoteAudio.cs'
    'windows\host\CablePlayback.cs'
    'windows\host\desktop_dictation.ps1'
    'firmware\build\codex_air_remote.bin'
    'firmware\build\partition_table\partition-table.bin'
)
foreach ($file in $files)
{
    Copy-Item -LiteralPath (Join-Path $repo $file) -Destination $runtime
}
$manifest = @{firmware = ($description.project_version -replace '^.*-g([a-f0-9]+)$', '$1'); esptool = '5.4.0'; files = @{}}
foreach ($file in Get-ChildItem $runtime -File | Where-Object Name -ne 'manifest.json')
{
    $manifest.files[$file.Name] = (Get-FileHash -LiteralPath $file.FullName).Hash
}
$manifest | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $runtime 'manifest.json') -Encoding UTF8
Write-Host "已打包 $($manifest.firmware) 和 esptool $($manifest.esptool)"
