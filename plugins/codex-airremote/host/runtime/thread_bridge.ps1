param(
    [switch] $Check,
    [switch] $ListDevices,
    [switch] $Probe,
    [switch] $PanelService
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
. (Join-Path $PSScriptRoot 'ble_device.ps1')
$utf8 = [Text.UTF8Encoding]::new($false)
$serviceId = [guid]'868c9bf4-4833-41b8-9624-7cd000000002'
$valueId = [guid]'868c9bf5-4833-41b8-9624-7cd000000002'
$root = Join-Path (Get-AppxPackage OpenAI.Codex).InstallLocation 'app'
$server = $null
$sequence = 0
$threads = @()
$target = $null
$recording = $null
$lastRequest = $null
$lastPage = $null
$titleImages = @{}
$pendingRead = $null
$stopSignal = $null
$connected = $null
$owner = $null
$ownsBridge = $false
$voiceErrorPath = Join-Path $env:LOCALAPPDATA 'CodexAirRemote\voice-error.txt'

# 仅保留最近 64 个操作阶段，不记录会话标题、音频或设备标识。
function Write-BridgeTrace([string] $stage, [string] $detail)
{
    $path = Join-Path $env:LOCALAPPDATA 'CodexAirRemote\bridge-status.txt'
    $entry = '{0:yyyy-MM-dd HH:mm:ss.fff} {1} {2}' -f (Get-Date), $stage, $detail
    $previous = @()

    if (!$PanelService)
    {
        return
    }
    try
    {
        $null = [IO.Directory]::CreateDirectory((Split-Path $path))
        if ([IO.File]::Exists($path))
        {
            $previous = @([IO.File]::ReadAllLines($path) | Select-Object -Last 63)
        }
        [IO.File]::WriteAllLines($path, ($previous + $entry), $utf8)
    }
    catch
    {
        Write-Warning '无法保存蓝牙桥接状态。'
    }
}

function Set-VoiceError([string] $message)
{
    if (!$PanelService)
    {
        return
    }
    try
    {
        if (!$message)
        {
            [IO.File]::Delete($voiceErrorPath)

            return
        }
        $null = [IO.Directory]::CreateDirectory((Split-Path $voiceErrorPath))
        [IO.File]::WriteAllText($voiceErrorPath, $message, $utf8)
    }
    catch
    {
        Write-Warning '无法保存语音状态。'
    }
}

function Test-Stop
{
    return $PanelService -and ($stopSignal.WaitOne(0) -or !(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue))
}

function Read-CodexMessage([int] $timeout)
{
    if (!$pendingRead)
    {
        $script:pendingRead = $server.StandardOutput.ReadLineAsync()
    }
    if (!$pendingRead.Wait($timeout))
    {
        return
    }
    $message = $pendingRead.Result
    $script:pendingRead = $null
    if (!$message)
    {
        throw 'Codex server unavailable'
    }
    $response = $message | ConvertFrom-Json
    return $response
}

function Invoke-Rpc([string] $method, $params)
{
    $script:sequence++
    $message = @{id = $sequence; method = $method; params = $params} | ConvertTo-Json -Compress -Depth 6
    $bytes = $utf8.GetBytes($message + [Environment]::NewLine)
    $server.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $server.StandardInput.BaseStream.Flush()
    do
    {
        $response = Read-CodexMessage 10000
        if (!$response)
        {
            throw 'Codex server timed out'
        }
    } while ($response.id -ne $sequence)
    if ($response.error)
    {
        throw "Codex request failed: $method"
    }
    return $response.result
}

function Start-Server
{
    $settings = [Diagnostics.ProcessStartInfo]::new((Join-Path $root 'resources\codex.exe'), 'app-server --listen stdio://')
    $settings.UseShellExecute = $false
    $settings.CreateNoWindow = $true
    $settings.RedirectStandardInput = $true
    $settings.RedirectStandardOutput = $true
    $settings.StandardOutputEncoding = $utf8
    $script:server = [Diagnostics.Process]::Start($settings)
    $null = Invoke-Rpc 'initialize' @{
        clientInfo = @{name = 'airremote'; version = '1.0'}
        capabilities = @{experimentalApi = $true}
    }
    $bytes = $utf8.GetBytes('{"method":"initialized","params":{}}' + [Environment]::NewLine)
    $server.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $server.StandardInput.BaseStream.Flush()
}

# 只读取最近七天更新过的主会话，按更新时间倒序分页。
function Get-Threads
{
    $cutoff = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 7 * 86400
    $cursor = $null
    $items = [Collections.Generic.List[object]]::new()
    $params = @{limit = 100; archived = $false; sortKey = 'updated_at'; sortDirection = 'desc'}

    do
    {
        if ($cursor)
        {
            $params.cursor = $cursor
        }
        $result = Invoke-Rpc 'thread/list' $params
        foreach ($item in $result.data)
        {
            if ([long]$item.updatedAt -le $cutoff)
            {
                return $items
            }
            if (!$item.ephemeral -and !$item.parentThreadId -and !$item.agentRole)
            {
                $items.Add($item)
            }
        }
        $cursor = $result.nextCursor
    } while ($cursor)

    return $items
}

function Get-LatestTurn([string] $threadId)
{
    $turns = Invoke-Rpc 'thread/turns/list' @{
        threadId = $threadId; limit = 1; sortDirection = 'desc'; itemsView = 'notLoaded'
    }

    return $turns.data[0]
}

function Get-State($item)
{
    if ($item.status.activeFlags -contains 'waitingOnApproval' -or $item.status.activeFlags -contains 'waitingOnUserInput')
    {
        return '等待确认'
    }
    $turn = Get-LatestTurn $item.id
    if (!$turn)
    {
        return '待提问'
    }
    switch ($turn.status)
    {
        'inProgress' { return '回答中' }
        'completed' { return '回答完成' }
        'interrupted' { return '已中断' }
        'failed' { return '回答失败' }
        default { return '状态未知' }
    }
}

function Get-TitleImage($item)
{
    $bitmap = [Drawing.Bitmap]::new(400, 48)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $format = [Drawing.StringFormat]::new()
    $font = [Drawing.Font]::new('Microsoft YaHei UI', 21, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
    $small = [Drawing.Font]::new('Microsoft YaHei UI', 15, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
    try
    {
        $format.Alignment = 'Center'
        $format.Trimming = 'EllipsisCharacter'
        $format.FormatFlags = 'NoWrap'
        $graphics.Clear([Drawing.Color]::Black)
        $graphics.TextRenderingHint = 'SingleBitPerPixelGridFit'
        $title = $item.name
        if (!$title)
        {
            $title = '未命名会话'
        }
        $graphics.DrawString($title, $font, [Drawing.Brushes]::White, [Drawing.RectangleF]::new(0, 0, 400, 30), $format)
        $graphics.DrawString((Get-State $item), $small, [Drawing.Brushes]::White, [Drawing.RectangleF]::new(0, 29, 400, 19), $format)
        $packed = $bitmap.Clone([Drawing.Rectangle]::new(0, 0, 400, 48), [Drawing.Imaging.PixelFormat]::Format1bppIndexed)
        try
        {
            $data = $packed.LockBits([Drawing.Rectangle]::new(0, 0, 400, 48), 'ReadOnly', 'Format1bppIndexed')
            try
            {
                $bytes = [byte[]]::new(2400)
                for ($y = 0; $y -lt 48; $y++)
                {
                    $line = [IntPtr]::Add($data.Scan0, $y * $data.Stride)
                    [Runtime.InteropServices.Marshal]::Copy($line, $bytes, $y * 25, 25)
                    [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($line, 25), $bytes, 1200 + $y * 25, 25)
                }
                return ,$bytes
            }
            finally
            {
                $packed.UnlockBits($data)
            }
        }
        finally
        {
            $packed.Dispose()
        }
    }
    finally
    {
        $small.Dispose()
        $font.Dispose()
        $format.Dispose()
        $graphics.Dispose()
        $bitmap.Dispose()
    }
}

function Get-Page([int] $index)
{
    if (!$threads.Count)
    {
        return @{flags = 0; data = [byte[]]::new(0)}
    }
    if ($index -ge $threads.Count)
    {
        return @{flags = 8; data = [byte[]]::new(0)}
    }
    $flags = 0
    $bytes = [byte[]]::new(7200)
    for ($row = 0; $row -lt 3; $row++)
    {
        $position = $index + $row - 1
        if ($position -ge 0 -and $position -lt $threads.Count)
        {
            if (!$titleImages.ContainsKey($position))
            {
                $titleImages[$position] = Get-TitleImage $threads[$position]
            }
            [Array]::Copy($titleImages[$position], 0, $bytes, $row * 2400, 2400)
            if ($row -eq 0)
            {
                $flags += 1
            }
            if ($row -eq 2)
            {
                $flags += 2
            }
        }
    }
    return @{flags = $flags; data = $bytes}
}

# 听写和播放在独立运行空间执行，蓝牙线程继续收帧、确认和处理取消。
function Start-Streaming
{
    $path = Join-Path $PSScriptRoot 'desktop_dictation.ps1'
    $worker = [PowerShell]::Create()
    $task = {
        param($path, $root, $title, $audio, $cancellation)

        $ErrorActionPreference = 'Stop'
        . $path
        Invoke-DesktopDictation $title $audio $cancellation
    }

    $recording.worker = $worker
    $null = $worker.AddScript($task.ToString()).AddArgument($path).AddArgument($root)
    $null = $worker.AddArgument($recording.title).AddArgument($recording.audio)
    $null = $worker.AddArgument($recording.cancel.Token)
    $recording.pending = $worker.BeginInvoke()
    Write-BridgeTrace '桌面听写' '开始接收实时音频'
}

function Clear-Recording
{
    if (!$recording)
    {
        return
    }
    try
    {
        $recording.cancel.Cancel()
        if ($recording.pending)
        {
            $null = $recording.worker.EndInvoke($recording.pending)
        }
    }
    catch
    {
        Write-BridgeTrace '结束听写' $_.Exception.GetBaseException().GetType().Name
    }
    finally
    {
        if ($recording.worker)
        {
            $recording.worker.Dispose()
        }
        $recording.audio.Dispose()
        $recording.cancel.Dispose()
        $script:recording = $null
    }
}

# ARD1 是开发板发来的低频状态通知，记录数值，不保留音频内容。
function Read-BoardDiagnostics($reader)
{
    $phase = $reader.ReadByte()
    $power = $reader.ReadByte()
    $rssi = [int]$reader.ReadByte()
    $depth = $reader.ReadByte()
    $system = $reader.ReadUInt16()
    $battery = $reader.ReadUInt16()
    $interval = $reader.ReadUInt16()
    $latency = $reader.ReadUInt16()
    $wait = $reader.ReadUInt16()
    $retries = $reader.ReadUInt16()
    $frames = $reader.ReadUInt16()
    $reason = $reader.ReadByte()
    $errors = $reader.ReadByte()
    $txLength = 0
    $elapsed = 0
    $heap = ''

    if ($reader.UnconsumedBufferLength -in 4, 12)
    {
        $txLength = $reader.ReadUInt16()
        $elapsed = $reader.ReadUInt16()
        if ($reader.UnconsumedBufferLength -eq 8)
        {
            $heap = " 空闲=$($reader.ReadUInt16() * 16) 最大块=$($reader.ReadUInt16() * 16) 最低=$($reader.ReadUInt16() * 16)"
            $heap += " 缓存=$($reader.ReadByte()) 帧 间隔=$($reader.ReadByte()) ms"
        }
    }

    if ($rssi -gt 127)
    {
        $rssi -= 256
    }
    $source = if ($power -band 2) { 'USB数据' } elseif ($power -band 1) { '外接供电' } else { '电池' }
    $signal = if ($rssi -eq 127) { '未知' } else { "$rssi dBm" }
    $timing = if ($interval) { "$($interval * 1.25) ms" } else { '未知' }
    $detail = "阶段=$phase 电源=$source VSYS=$system mV BAT=$battery mV RSSI=$signal 间隔=$timing 延迟=$latency"
    $detail += " 帧数=$frames 队列峰值=$depth 重试=$retries 最长等待=$wait ms 原因=$reason 错误位=$errors"
    $detail += " 发送包长=$txLength 字节 录音耗时=$elapsed ms"
    Write-BridgeTrace '板端诊断' ($detail + $heap)
}

# 使用 WinRT 数据读取器识别控制通知，避免依赖 COM 对象的动态 Length 属性。
function Read-Request($reader)
{
    $id = $reader.ReadUInt32()
    $index = $reader.ReadUInt16()
    $command = $reader.ReadByte()
    $direction = $reader.ReadByte()
    $compress = $command -in 1, 2, 7 -and ($direction -band 64)

    if ($compress)
    {
        $direction = $direction -band 191
    }

    return @{id = $id; index = $index; command = $command; direction = $direction; compress = $compress}
}

function Receive-Audio($buffer)
{
    $reader = [Windows.Storage.Streams.DataReader,Windows.Storage.Streams,ContentType=WindowsRuntime].GetMethod("FromBuffer").Invoke($null, @($buffer))

    try
    {
        $reader.ByteOrder = 'LittleEndian'
        if ($reader.UnconsumedBufferLength -eq 8)
        {
            $script:nextRequest = Read-Request $reader

            return $false
        }
        if ($reader.UnconsumedBufferLength -in 24, 28, 36 -and $reader.ReadUInt32() -eq 0x31445241)
        {
            Read-BoardDiagnostics $reader

            return [bool]$recording
        }
        if ($reader.UnconsumedBufferLength -notin 168, 208)
        {
            return $false
        }
        $id = $reader.ReadUInt32()
        $number = $reader.ReadUInt16()
        $samples = $reader.ReadUInt16()
        if (!$recording -or $id -ne $recording.id)
        {
            return $true
        }
        $recording.lastAudio.Restart()
        if ($reader.UnconsumedBufferLength -eq 200 -and !$recording.resume)
        {
            $recording.invalid = $true
            $recording.cancel.Cancel()

            return $true
        }
        if ($recording.resume -and ($number -lt $recording.next -or ($recording.ended -and !$samples)))
        {
            $recording.ackDue = $true

            return $true
        }
        if ($recording.resume -and $number -gt $recording.next -and $number -le 3000)
        {
            $recording.ackDue = $true

            return $true
        }
        if ($recording.ended -or $number -ne $recording.next -or $number -gt 3000 -or
            ($samples -and $samples -ne 2 * $reader.UnconsumedBufferLength) -or
            ($recording.frameSize -and $recording.frameSize -ne $reader.UnconsumedBufferLength) -or
            ($samples -and ($number + 1) * $samples -gt 960000))
        {
            if (!$recording.invalid)
            {
                Write-BridgeTrace '帧序异常' "预期=$($recording.next) 收到=$number 样本数=$samples"
            }
            $recording.invalid = $true
            $recording.cancel.Cancel()
            return $true
        }
        if (!$samples)
        {
            $recording.ended = $true
            $recording.ackDue = $recording.resume
            return $true
        }
        if ($recording.invalid)
        {
            return $true
        }
        $recording.frameSize = $reader.UnconsumedBufferLength
        $bytes = [byte[]]::new($recording.frameSize)
        $reader.ReadBytes($bytes)
        $recording.audio.AddFrame($bytes)
        $recording.next++
        if ($recording.next -eq 1)
        {
            Start-Streaming
        }
        if ($recording.resume -and ($recording.next - $recording.confirmed -ge 5 -or
            $recording.ackClock.ElapsedMilliseconds -ge 100))
        {
            $recording.ackDue = $true
        }
        return $true
    }
    finally
    {
        ([System.IDisposable]$reader).Dispose()
    }
}

# 发送请求的读取可能先于最后一个通知回调完成，先消化队列再校验结束帧。
function Read-AudioNotification($queue, [int] $timeout)
{
    $event = $null
    $buffer = $null

    if (!$queue.TryTake([ref]$event, $timeout))
    {
        return $false
    }
    $buffer = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattValueChangedEventArgs].GetProperty('CharacteristicValue').GetValue($event)

    return Receive-Audio $buffer
}

function Wait-RecordingEnd($queue)
{
    $timer = [Diagnostics.Stopwatch]::StartNew()

    while (!$recording.ended -and !$recording.invalid -and $timer.ElapsedMilliseconds -lt 1500)
    {
        $null = Read-AudioNotification $queue 50
    }
    Write-BridgeTrace '结束帧' "等待 $($timer.ElapsedMilliseconds) ms 帧数=$($recording.next) 结束=$($recording.ended)"
}

function Send-Question($item, $progress)
{
    $pending = $recording.pending

    if (!$pending -or !$recording.ended -or $recording.invalid -or $recording.next -lt 5)
    {
        Write-BridgeTrace '录音不完整' "帧数=$($recording.next) 结束=$($recording.ended) 丢帧=$($recording.invalid)"
        throw '录音不完整，请重新录制至少一秒。'
    }
    $current = (Invoke-Rpc 'thread/read' @{threadId = $item.id; includeTurns = $false}).thread
    if ($current.id -ne $item.id -or $current.status.type -eq 'active' -or (Get-State $current) -in '回答中', '等待确认')
    {
        throw '会话正在回答或等待确认，请等会话空闲后再发送。'
    }
    if ($current.name -cne $recording.title -or
        @($threads | Where-Object name -eq $current.name).Count -ne 1)
    {
        throw '会话标题为空或重复，无法确认目标。'
    }
    $previous = Get-LatestTurn $item.id
    $script:bridgeStage = '桌面听写'
    Write-BridgeTrace $bridgeStage "收到 $($recording.next) 帧，等待尾音"
    if ($progress)
    {
        & $progress 128
    }
    $recording.audio.Complete()
    $recording.pending = $null
    $null = $recording.worker.EndInvoke($pending)
    $script:bridgeStage = '等待桌面发送确认'
    Write-BridgeTrace $bridgeStage '已提交'
    if ($progress)
    {
        & $progress 129
    }
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    do
    {
        Start-Sleep -Milliseconds 350
        $newTurn = Get-LatestTurn $item.id
        if ($newTurn.id -and $newTurn.id -ne $previous.id)
        {
            return $true
        }
    } while ($deadline.ElapsedMilliseconds -lt 12000)

    Write-BridgeTrace $bridgeStage '12 秒内未确认'
    Set-VoiceError '未确认消息是否发送成功。请先检查桌面会话，避免重复发送。'

    return $false
}

# 后台刷新只需传变化的行，旧版设备仍使用整页响应。
function Get-PageUpdate($page, $previous, [bool] $extended)
{
    $changed = @()
    $old = [byte[]]::new(2400)
    $row = $null
    $offset = 0
    $data = [byte[]]::new(2400)

    if (!$previous -or $page.data.Length -ne 7200 -or $previous.data.Length -ne 7200 -or
        $previous.flags -ne $page.flags)
    {
        return $page
    }
    if ([System.Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($page.data, $previous.data))
    {
        return @{flags = 32; data = [byte[]]::new(0)}
    }
    if (!$extended)
    {
        return $page
    }
    for ($row = 0; $row -lt 3; $row++)
    {
        $offset = $row * 2400
        [Array]::Copy($page.data, $offset, $data, 0, 2400)
        [Array]::Copy($previous.data, $offset, $old, 0, 2400)
        if (![System.Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($data, $old))
        {
            $changed += $row
        }
    }
    if ($changed.Count -ne 1)
    {
        return $page
    }
    $row = $changed[0]
    [Array]::Copy($page.data, $row * 2400, $data, 0, 2400)

    return @{flags = (128 + $row * 4 + $page.flags); data = $data}
}

function Invoke-Control([int] $command, [int] $index, [uint32] $id, [int] $direction, $progress)
{
    if ($command -in 1, 3, 6)
    {
        Clear-Recording
    }
    if ($command -eq 1)
    {
        $script:threads = @(Get-Threads)
        $script:target = $null
        $script:lastPage = $null
    }
    if ($command -in 1, 2, 7)
    {
        if ($command -ne 1 -and $threads.Count -and
            [long]$threads[-1].updatedAt -le [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 7 * 86400)
        {
            return @{flags = 8; data = [byte[]]::new(0)}
        }
        if ($command -ne 1 -and !$threads.Count)
        {
            return @{flags = 8; data = [byte[]]::new(0)}
        }
        if ($command -ne 2)
        {
            $titleImages.Clear()
        }
        if ($command -eq 2 -and $direction -in 129, 130 -and $index -lt $threads.Count)
        {
            $flags = [int]($index -gt 0) + 2 * [int]($index + 1 -lt $threads.Count)
            $script:lastPage = $null

            return @{flags = $flags; data = [byte[]]::new(0)}
        }
        $page = Get-Page $index
        $script:pendingPage = $page
        if ($command -eq 7)
        {
            return Get-PageUpdate $page $lastPage ($direction -eq 128)
        }
        if ($command -eq 2 -and $direction -in 1, 2 -and $page.data.Length)
        {
            $offset = if ($direction -eq 1) { 0 } else { 4800 }
            $row = [byte[]]::new(2400)

            [Array]::Copy($page.data, $offset, $row, 0, $row.Length)
            return @{flags = $page.flags; data = $row}
        }
        return $page
    }
    $reply = @{flags = 0; data = [byte[]]::new(0)}
    if ($index -ge $threads.Count)
    {
        $reply.flags = 8
        return $reply
    }
    $item = $threads[$index]
    if (!$item -or ($command -ne 3 -and $target -ne $item.id))
    {
        $reply.flags = 8
        return $reply
    }
    if ($command -eq 3)
    {
        $script:target = $null
        $threadId = [guid]::Parse($item.id)
        Start-Process -FilePath "codex://threads/$threadId"
        $script:target = $item.id
        if ($item.name -and @($threads | Where-Object name -eq $item.name).Count -eq 1)
        {
            Show-LatestAnswer $item.name
        }

        return $reply
    }
    if ($command -in 8, 9)
    {
        if ($recording -or !$item.name -or @($threads | Where-Object name -eq $item.name).Count -ne 1)
        {
            throw '无法确认当前会话，请重新打开。'
        }
        $step = if ($command -eq 8) { -1 } else { 1 }
        Move-Conversation $item.name $step

        return $reply
    }
    if ($command -eq 4)
    {
        Set-VoiceError ''
        if (![CablePlayback]::Available())
        {
            throw '请先安装 VB-CABLE 并在 Codex 中选用 CABLE Output。'
        }
        Clear-Recording
        if (!$item.name -or @($threads | Where-Object name -eq $item.name).Count -ne 1)
        {
            throw '会话标题为空或重复，无法确认目标。'
        }
        $script:recording = @{
            id = $id; threadId = $item.id; title = $item.name
            audio = [AirRemoteAudio]::new(); cancel = [Threading.CancellationTokenSource]::new()
            worker = $null; pending = $null
            next = 0; invalid = $false; ended = $false; frameSize = 0
            resume = $direction -eq 128; confirmed = 0; ackDue = $false
            ackClock = [Diagnostics.Stopwatch]::StartNew()
            lastAudio = [Diagnostics.Stopwatch]::StartNew()
        }
        $reply.flags = if ($recording.resume) { 48 } else { 16 }
    }
    elseif ($command -eq 5)
    {
        try
        {
            if (!$recording -or $recording.threadId -ne $item.id)
            {
                throw '录音与目标会话不匹配，请重新选择会话并录音。'
            }
            if (!(Send-Question $item $progress))
            {
                $reply.flags = 64
            }
        }
        finally
        {
            Clear-Recording
        }
    }
    elseif ($command -ne 6)
    {
        throw 'Unsupported command'
    }
    return $reply
}

# 写入长页面期间检查通知队列，遇到更新的请求就停止发送旧分片。
function Test-NewPageRequest($queue, [uint32] $id)
{
    $event = $null
    $buffer = $null

    while ($queue.TryTake([ref]$event, 0))
    {
        $buffer = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattValueChangedEventArgs].GetProperty('CharacteristicValue').GetValue($event)
        $null = Receive-Audio $buffer
        if ($nextRequest -and $nextRequest.id -ne $id)
        {
            return $true
        }
    }

    return $false
}

# 每个分片独立编码，两个字节的零游程标记不会跨越分片边界。
function Get-PackedPage([byte[]] $data, [int] $capacity)
{
    $chunks = [Collections.Generic.List[object]]::new()
    $buffer = [byte[]]::new($capacity)
    $offset = 0
    $start = 0
    $filled = 0
    $run = 0

    while ($offset -lt $data.Length)
    {
        $start = $offset
        $filled = 0
        while ($offset -lt $data.Length -and $filled -lt $capacity)
        {
            if ($data[$offset] -ne 0)
            {
                $buffer[$filled++] = $data[$offset++]
                continue
            }
            if ($filled + 2 -gt $capacity)
            {
                break
            }
            $run = 1
            while ($run -lt 255 -and $offset + $run -lt $data.Length -and !$data[$offset + $run])
            {
                $run++
            }
            $buffer[$filled++] = 0
            $buffer[$filled++] = $run
            $offset += $run
        }
        $chunks.Add(@{offset = $start; bytes = [byte[]]$buffer[0..($filled - 1)]})
    }

    return $chunks
}

function Write-Reply($characteristic, [uint32] $id, $reply, $device, $queue = $null, [bool] $compress = $false)
{
    $length = $reply.data.Length
    if ($length -notin 0, 2400, 7200)
    {
        throw 'Invalid BLE title payload length'
    }
    $option = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattWriteOption,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]::WriteWithResponse
    $bufferType = [Windows.Storage.Streams.IBuffer,Windows.Storage.Streams,ContentType=WindowsRuntime]
    $method = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattCharacteristic].GetMethod('WriteValueAsync', [type[]]@($bufferType, $option.GetType()))
    $capacity = [Math]::Min(500, [int]$characteristic.Service.Session.MaxPduSize - 11)
    if ($capacity -le 0)
    {
        throw 'Invalid BLE MTU'
    }
    $part = $null
    $offset = 0
    $chunkIndex = 0
    $count = [byte]($length / 2400)
    $chunks = @()
    if ($compress -and $length -and $capacity -ge 2)
    {
        $chunks = @(Get-PackedPage $reply.data $capacity)
        if ($chunks.Count -lt [Math]::Ceiling($length / $capacity))
        {
            $count = $count -bor 128
            Write-BridgeTrace '列表压缩' "$length 字节，$($chunks.Count) 个分片"
        }
        else
        {
            $chunks = @()
        }
    }
    do
    {
        if ($length -and $queue -and (Test-NewPageRequest $queue $id))
        {
            Write-BridgeTrace '页面已更新' "停止旧页回传，已写 $offset 字节"

            return $false
        }
        if ($chunks.Count)
        {
            $chunk = $chunks[$chunkIndex]
            $payload = $chunk.bytes
            $chunkIndex++
            $next = if ($chunkIndex -lt $chunks.Count) { $chunks[$chunkIndex].offset } else { $length }
        }
        else
        {
            $next = [Math]::Min($offset + $capacity, $length)
            $payload = $null
            if ($length)
            {
                $payload = [byte[]]$reply.data[$offset..($next - 1)]
            }
        }
        $writer = [Windows.Storage.Streams.DataWriter,Windows.Storage.Streams,ContentType=WindowsRuntime]::new()
        try
        {
            $writer.ByteOrder = 'LittleEndian'
            $writer.WriteUInt32($id)
            $writer.WriteUInt16($offset)
            $writer.WriteByte($count)
            $writer.WriteByte($reply.flags)
            if ($length)
            {
                $writer.WriteBytes($payload)
            }
            $part = [Diagnostics.Stopwatch]::StartNew()
            $operation = $method.Invoke($characteristic, @($writer.DetachBuffer(), $option))
            $result = Wait-Result $operation ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattCommunicationStatus,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]) -device $device
            if ($length -and $part.ElapsedMilliseconds -ge 250)
            {
                Write-BridgeTrace '慢分片' "偏移=$offset 写入=$($part.ElapsedMilliseconds) ms"
            }
            if ($result -ne 'Success')
            {
                $script:bridgeStage = "蓝牙写入 $result"
                throw 'BLE write failed'
            }
        }
        finally
        {
            ([System.IDisposable]$writer).Dispose()
        }
        $offset = $next
    } while ($offset -lt $length)

    return $true
}

# 累计确认号表示下一帧的序号，结束帧也计入确认。
function Confirm-Audio($characteristic, $device)
{
    $writer = $null
    $option = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattWriteOption,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]::WriteWithoutResponse
    $next = $recording.next + [int]$recording.ended
    $result = $null
    $bufferType = [Windows.Storage.Streams.IBuffer,Windows.Storage.Streams,ContentType=WindowsRuntime]
    $method = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattCharacteristic].GetMethod('WriteValueAsync', [type[]]@($bufferType, $option.GetType()))
    $operation = $null

    $writer = [Windows.Storage.Streams.DataWriter,Windows.Storage.Streams,ContentType=WindowsRuntime]::new()
    try
    {
        $writer.ByteOrder = 'LittleEndian'
        $writer.WriteUInt32($recording.id)
        $writer.WriteUInt16($next)
        $operation = $method.Invoke($characteristic, @($writer.DetachBuffer(), $option))
        $result = Wait-Result $operation ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattCommunicationStatus,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]) -timeout 500 -device $device
        if ($result -ne 'Success')
        {
            throw '蓝牙录音确认失败。'
        }
        $recording.confirmed = $next
        $recording.ackDue = $false
        $recording.ackClock.Restart()
    }
    finally
    {
        ([System.IDisposable]$writer).Dispose()
    }
}

# Windows PowerShell 5.1 通过 WinRT 的事件令牌订阅通知，回调线程只负责入队。
function Register-Notifications($characteristic)
{
    $type = [Windows.Devices.Bluetooth.GenericAttributeProfile.GattCharacteristic,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]
    $handlerType = $type.GetEvent('ValueChanged').EventHandlerType
    $types = $handlerType.GetGenericArguments()
    $sender = [Linq.Expressions.Expression]::Parameter($types[0], 'sender')
    $event = [Linq.Expressions.Expression]::Parameter($types[1], 'event')
    $queue = [Collections.Concurrent.BlockingCollection[object]]::new()
    $enqueue = [Linq.Expressions.Expression]::Call(
        [Linq.Expressions.Expression]::Constant($queue), $queue.GetType().GetMethod('Add', [type[]]@([object])),
        [Linq.Expressions.Expression]::Convert($event, [object]))
    $handler = [Linq.Expressions.Expression]::Lambda($handlerType, $enqueue, [Linq.Expressions.ParameterExpression[]]@($sender, $event)).Compile()
    $token = $type.GetMethod('add_ValueChanged').Invoke($characteristic, @($handler))
    return @{type = $type; token = $token; queue = $queue; handler = $handler}
}

function Connect-Board
{
    $script:bridgeStage = '查找设备'
    $script:lastPage = $null
    $board = Get-Board
    $device = Wait-Result ([Windows.Devices.Bluetooth.BluetoothLEDevice]::FromIdAsync($board.Id)) ([Windows.Devices.Bluetooth.BluetoothLEDevice])
    $service = $null
    $subscription = $null
    $snapshot = $null

    $script:nextRequest = $null
    try
    {
        $script:bridgeStage = '发现会话服务'
        $result = Wait-Result ($device.GetGattServicesForUuidAsync($serviceId, 'Uncached')) ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattDeviceServicesResult,Windows.Devices.Bluetooth,ContentType=WindowsRuntime])
        if ($result.Status -ne 'Success' -or !$result.Services.Count)
        {
            throw "Codex BLE service unavailable ($($result.Status))"
        }
        $service = ($result.Services | Select-Object -First 1)
        $result = Wait-Result ($service.GetCharacteristicsForUuidAsync($valueId, 'Uncached')) ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattCharacteristicsResult,Windows.Devices.Bluetooth,ContentType=WindowsRuntime])
        $characteristic = ($result.Characteristics | Select-Object -First 1)
        if (!$characteristic)
        {
            throw 'Codex characteristic unavailable'
        }
        $script:bridgeStage = '订阅通知'
        $subscription = Register-Notifications $characteristic
        $result = Wait-Result ($characteristic.WriteClientCharacteristicConfigurationDescriptorAsync('Notify')) ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattCommunicationStatus,Windows.Devices.Bluetooth,ContentType=WindowsRuntime])
        if ($result -ne 'Success')
        {
            throw 'BLE subscription failed'
        }
        while ($true)
        {
            if (Test-Stop)
            {
                return
            }
            $script:bridgeStage = '读取请求'
            if ($device.ConnectionStatus -ne 'Connected')
            {
                throw '蓝牙链路已断开。'
            }
            if (!$nextRequest -and (!$snapshot -or $snapshot.ElapsedMilliseconds -ge 8000))
            {
                $result = Wait-Result ($characteristic.ReadValueAsync('Uncached')) ([Windows.Devices.Bluetooth.GenericAttributeProfile.GattReadResult,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]) -device $device
                if ($result.Status -ne 'Success')
                {
                    $script:bridgeStage = "蓝牙读取 $($result.Status)"
                    throw 'BLE read failed'
                }
                $reader = [Windows.Storage.Streams.DataReader,Windows.Storage.Streams,ContentType=WindowsRuntime].GetMethod('FromBuffer').Invoke($null, @($result.Value))
                try
                {
                    $reader.ByteOrder = 'LittleEndian'
                    if ($reader.UnconsumedBufferLength -ne 8)
                    {
                        throw 'Invalid BLE request length'
                    }
                    $script:nextRequest = Read-Request $reader
                    $snapshot = [Diagnostics.Stopwatch]::StartNew()
                }
                finally
                {
                    ([System.IDisposable]$reader).Dispose()
                }
            }
            if ($recording -and $recording.resume -and $recording.ackDue)
            {
                Confirm-Audio $characteristic $device
            }
            $id = $nextRequest.id
            $index = $nextRequest.index
            $command = $nextRequest.command
            $direction = $nextRequest.direction
            $compress = $nextRequest.compress
            $script:nextRequest = $null
            if ($connected -and !$connected.WaitOne(0))
            {
                $null = $connected.Set()
                Write-BridgeTrace '蓝牙已连接' "MTU=$($characteristic.Service.Session.MaxPduSize)"
                Write-Host 'Codex Air Remote connected'
            }
            if ($Probe)
            {
                Write-Host 'Encrypted characteristic readable'
                return
            }
            # 仅在开发板确认请求已清空后解除去重，避免重连时重复发送。
            if (!$command)
            {
                $script:lastRequest = $null
            }
            if ($command -and $id -ne $lastRequest)
            {
                $script:lastRequest = $id
                $script:pendingPage = $null
                $progress = $null
                $timer = [Diagnostics.Stopwatch]::StartNew()
                $script:bridgeStage = "处理请求 $command"
                if ($command -in 4, 5, 6)
                {
                    Write-BridgeTrace $bridgeStage '开始'
                }
                try
                {
                    if ($command -eq 5 -and $recording -and !$recording.ended)
                    {
                        $script:bridgeStage = '等待音频结束帧'
                        Wait-RecordingEnd $subscription.queue
                    }
                    if ($command -eq 6)
                    {
                        $reason = switch ($direction)
                        {
                            0 { '普通取消' }
                            1 { '麦克风读取失败' }
                            2 { '蓝牙发送重试超时' }
                            3 { '蓝牙链路不可用' }
                            4 { '录音达到上限' }
                            5 { '麦克风启动失败' }
                            6 { '音频缓冲已满' }
                            default { '未识别的取消原因' }
                        }
                        Write-BridgeTrace '取消录音' "$reason 帧数=$($recording.next)"
                    }
                    if ($command -eq 5 -and $direction -eq 128)
                    {
                        $progress = {
                            param([int] $stage)

                            $null = Write-Reply $characteristic $id @{flags = $stage; data = [byte[]]::new(0)} $device
                        }
                    }
                    $reply = Invoke-Control $command $index $id $direction $progress
                }
                catch
                {
                    Write-BridgeTrace $bridgeStage $_.Exception.GetBaseException().GetType().Name
                    Write-Warning $_.Exception.Message
                    if ($command -in 4, 5)
                    {
                        Set-VoiceError ($_.Exception.GetBaseException().Message)
                    }
                    $reply = @{flags = 4; data = [byte[]]::new(0)}
                }
                $script:bridgeStage = "回复请求 $command"
                $prepareMs = $timer.ElapsedMilliseconds
                if (!(Write-Reply $characteristic $id $reply $device $subscription.queue $compress))
                {
                    $script:lastPage = $null
                    continue
                }
                if ($pendingPage)
                {
                    $script:lastPage = $pendingPage
                }
                if ($command -in 4, 5, 6 -or $timer.ElapsedMilliseconds -ge 1500)
                {
                    $writeMs = $timer.ElapsedMilliseconds - $prepareMs

                    Write-BridgeTrace $bridgeStage "处理 $prepareMs ms 蓝牙回传 $writeMs ms 数据=$($reply.data.Length) 标志=$($reply.flags)"
                }
            }
            while (!$nextRequest)
            {
                $script:bridgeStage = if ($recording) { '接收录音' } else { '等待通知' }
                $wait = if ($recording) { 250 } else { 1000 }
                if ($recording -and (Test-Stop))
                {
                    return
                }
                $audio = Read-AudioNotification $subscription.queue $wait
                if ($recording -and $recording.resume -and $recording.ackDue)
                {
                    Confirm-Audio $characteristic $device
                }
                if (!$audio -and !$nextRequest -and $recording -and
                    $recording.lastAudio.ElapsedMilliseconds -ge 5000)
                {
                    Write-BridgeTrace $bridgeStage "音频超时 已接收 $($recording.next) 帧"
                    Set-VoiceError '录音中断，5 秒内未收到音频，请重新录音。'
                    Clear-Recording
                }
                if ($device.ConnectionStatus -ne 'Connected')
                {
                    throw '蓝牙链路已断开。'
                }
                if (!$audio -and !$nextRequest -and $snapshot.ElapsedMilliseconds -ge 8000)
                {
                    break
                }
            }
        }
    }
    finally
    {
        if ($connected)
        {
            $null = $connected.Reset()
        }
        if ($recording -and $recording.resume -and !$recording.invalid -and !(Test-Stop) -and
            $recording.lastAudio.ElapsedMilliseconds -lt 5000)
        {
            $recording.ackDue = $true
            Write-BridgeTrace '等待续传' "已收 $($recording.next) 帧"
        }
        elseif ($recording -and !$recording.ended -and !(Test-Stop))
        {
            $gapMs = $recording.lastAudio.ElapsedMilliseconds

            Write-BridgeTrace '录音中断' "收到 $($recording.next) 帧，距最后一帧 $gapMs ms，丢帧=$($recording.invalid)"
            Set-VoiceError '蓝牙连接中断，录音已停止，请重新录音。'
            Clear-Recording
        }
        else
        {
            Clear-Recording
        }
        if ($subscription)
        {
            $null = $subscription.type.GetMethod('remove_ValueChanged').Invoke($characteristic, @($subscription.token))
            $subscription.queue.Dispose()
        }
        if ($service)
        {
            ([System.IDisposable]$service).Dispose()
        }
        if ($device)
        {
            ([System.IDisposable]$device).Dispose()
        }
    }
}

try
{
    if ($ListDevices)
    {
        (Get-Board).Name
        return
    }
    if ($Probe)
    {
        Connect-Board
        return
    }
    if ($PanelService)
    {
        $owner = [Threading.Mutex]::new($false, 'Local\AirRemoteBridge')
        try
        {
            $ownsBridge = $owner.WaitOne(0)
        }
        catch [Threading.AbandonedMutexException]
        {
            $ownsBridge = $true
        }
        if (!$ownsBridge)
        {
            return
        }
        $stopSignal = [Threading.EventWaitHandle]::new($false, 'ManualReset', 'Local\AirRemoteStop')
        $connected = [Threading.EventWaitHandle]::new($false, 'ManualReset', 'Local\AirRemoteConnected')
        Set-VoiceError ''
    }
    Add-Type -Path (Join-Path $PSScriptRoot "AirRemoteAudio.cs")
    Add-Type -Path (Join-Path $PSScriptRoot "CablePlayback.cs")
    . (Join-Path $PSScriptRoot 'desktop_dictation.ps1')
    Start-Server
    if ($Check)
    {
        $script:threads = @(Get-Threads)
        $page = Get-Page 0
        if ($threads.Count -gt 1)
        {
            $last = Get-Page ($threads.Count - 1)
            if ($page.flags -ne 2 -or $last.flags -ne 1)
            {
                throw 'Invalid list boundaries'
            }
        }
        if ($threads.Count -and (!$page.data.Length -or !$page.data[2400..4799].Where({$_ -ne 0}, 'First').Count))
        {
            throw 'Empty title bitmap'
        }
        Write-Host "VB-CABLE ready: $([CablePlayback]::Available())"
        Write-Host "Codex threads: $($threads.Count), bitmap: $($page.data.Length) bytes"
        return
    }
    while (!(Test-Stop))
    {
        try
        {
            Connect-Board
        }
        catch
        {
            $reason = $_.Exception.GetBaseException()
            $detail = '断开 {0} 0x{1:X8}' -f $reason.GetType().Name, $reason.HResult
            Write-BridgeTrace $bridgeStage $detail
            Write-Warning $_.Exception.Message
            if ($recording -and $recording.lastAudio.ElapsedMilliseconds -ge 5000)
            {
                Set-VoiceError '蓝牙中断，录音不完整，请重新录音。'
                Clear-Recording
            }
            $delay = if ($recording) { 100 } else { 1000 }
            if ($stopSignal.WaitOne($delay))
            {
                break
            }
        }
    }
}
finally
{
    Clear-Recording
    if ($server)
    {
        if (!$server.HasExited)
        {
            $server.Kill()
        }
        $server.Dispose()
    }
    if ($connected)
    {
        $connected.Dispose()
    }
    if ($stopSignal)
    {
        $stopSignal.Dispose()
    }
    if ($owner)
    {
        if ($ownsBridge)
        {
            $owner.ReleaseMutex()
        }
        $owner.Dispose()
    }
}
