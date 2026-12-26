function Get-CableInstaller([string] $folder)
{
    $uri = 'https://download.vb-audio.com/Download_CABLE/VBCABLE_Driver_Pack46.zip'
    $expected = 'BC44E8974191A5A2427D6C979E2DAB08DBB09925F3F435DFA2F0BA3E45B6EB90'
    $archive = Join-Path $folder 'VBCABLE_Driver_Pack46.zip'
    $package = Join-Path $folder 'driver'
    $installer = Join-Path $package 'VBCABLE_Setup_x64.exe'

    Invoke-WebRequest -Uri $uri -UseBasicParsing -TimeoutSec 60 -OutFile $archive
    if ((Get-Digest $archive) -ne $expected)
    {
        throw 'VB-CABLE 安装包校验失败。请更新插件或从 VB-Audio 官网下载安装。'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($archive, $package)
    if ((Get-AuthenticodeSignature -LiteralPath $installer).Status -ne 'Valid')
    {
        throw 'VB-CABLE 安装程序的数字签名无效，已停止安装。'
    }

    return $installer
}

function Install-VoiceDriver
{
    $folder = Join-Path ([IO.Path]::GetTempPath()) ('AirRemote-' + [guid]::NewGuid())
    $process = $null
    $device = $null

    if (Test-VoiceReady)
    {
        return Get-VoiceStatus
    }
    $device = Get-CimInstance Win32_SoundDevice | Where-Object Name -Match 'VB-Audio Virtual Cable'
    if ($device)
    {
        return '已安装 VB-CABLE，但音频端点不完整。请重启电脑并检查 Windows 声音设置。'
    }
    $null = [IO.Directory]::CreateDirectory($folder)
    try
    {
        $installer = Get-CableInstaller $folder
        if (Test-VoiceReady)
        {
            return Get-VoiceStatus
        }
        $options = @{
            FilePath = $installer
            WorkingDirectory = Split-Path $installer
            Verb = 'RunAs'
            PassThru = $true
            Wait = $true
        }
        $process = Start-Process @options
        if ($process.ExitCode -notin 0, 3010)
        {
            throw "VB-CABLE 安装程序退出，代码 $($process.ExitCode)。请检查安装结果后重试。"
        }

        return '安装程序已退出。若已安装，请重启电脑，再在 Codex 麦克风设置中选择 CABLE Output。'
    }
    catch
    {
        $cause = $_.Exception.GetBaseException()

        if ($cause -is [ComponentModel.Win32Exception] -and $cause.NativeErrorCode -eq 1223)
        {
            return '已取消管理员授权。点击“配置语音”可重新开始。'
        }

        throw
    }
    finally
    {
        if ($process)
        {
            $process.Dispose()
        }
        Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
    }
}
