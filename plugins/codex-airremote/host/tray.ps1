$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$owner = [Threading.Mutex]::new($false, 'Local\AirRemoteTray')
$owned = $false
$worker = $null
$task = $null
$timer = $null
$tray = $null
$menu = $null
$form = $null
$port = $null
$operation = ''
$queuedAction = ''
$exitRequested = $false
$lastStatus = ''
$voiceReady = $false
$voiceNotice = ''
$nextRefresh = [DateTime]::UtcNow
$trayIcon = $null
$hostPath = $PSScriptRoot
$uiFont = [Drawing.Font]::new('Microsoft YaHei UI', 10)
$titleFont = [Drawing.Font]::new('Microsoft YaHei UI', 15, [Drawing.FontStyle]::Bold)
$ink = [Drawing.Color]::FromArgb(25, 40, 57)
$muted = [Drawing.Color]::FromArgb(84, 101, 120)
$accent = [Drawing.Color]::FromArgb(14, 116, 106)
$background = [Drawing.Color]::FromArgb(245, 248, 250)
$white = [Drawing.Color]::White

function New-Label([string] $text, [int] $x, [int] $y, [int] $width)
{
    $label = [Windows.Forms.Label]::new()

    $label.Text = $text
    $label.SetBounds($x, $y, $width, 32)
    $label.ForeColor = $ink
    $label.TextAlign = 'MiddleLeft'
    $form.Controls.Add($label)

    return $label
}

function New-Button([string] $text, [int] $x, [int] $y, [int] $width, [string] $action)
{
    $button = [Windows.Forms.Button]::new()

    $button.Text = $text
    $button.Tag = $action
    $button.SetBounds($x, $y, $width, 36)
    $button.FlatStyle = 'Flat'
    $button.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(205, 217, 226)
    $button.BackColor = $white
    $button.Cursor = [Windows.Forms.Cursors]::Hand
    $button.Add_Click({param($sender, $eventArgs) Invoke-PanelAction $sender.Tag})
    $form.Controls.Add($button)

    return $button
}

function Set-Busy([bool] $busy)
{
    foreach ($item in $buttons)
    {
        $item.Enabled = !$busy
    }
    foreach ($item in $usbButtons)
    {
        $item.Enabled = !$busy -and [bool]$port
    }
    $zone.Enabled = !$busy
    $exitItem.Enabled = !$busy
}

function Show-Panel
{
    $form.Show()
    $form.WindowState = 'Normal'
    $form.Activate()
    if (!$task)
    {
        Invoke-PanelAction 'scan'
    }
}

function Invoke-PanelAction([string] $action, [string] $token = '')
{
    $arguments = @{action = $action; port = $port; zone = [int]$zone.Value; token = $token}
    $answer = $null
    $messages = @{
        voice = '正在下载并校验 VB-CABLE。请在 Windows 提示时授权，然后点击 Install Driver。'
        start = '正在启动桥接…'
        stop = '正在停止桥接…'
        connect = '正在连接开发板，首次配对请按 Windows 提示确认。'
        sync = '正在同步时间和时区…'
        prepare = '正在核对设备和固件…'
        backup = '正在备份并校验 NVS…'
        flash = '正在备份、烧录和校验。请保持 USB 连接。'
    }

    if ($task)
    {
        if ($operation -eq 'scan' -and $action -ne 'scan' -and !$queuedAction)
        {
            $script:queuedAction = $action
        }

        return
    }
    if ($action -eq 'voice')
    {
        if ($voiceReady)
        {
            $feedback.Text = '请在 Codex 设置中将麦克风选为 CABLE Output (VB-Audio Virtual Cable)。'
            $feedback.ForeColor = $muted

            return
        }
        $answer = [Windows.Forms.MessageBox]::Show($form,
            "下载并安装 VB-Audio 的 VB-CABLE 驱动？`n`n需要管理员授权。请在安装窗口点击 Install Driver，完成后重启电脑。",
            '配置语音', 'YesNo', 'Question', 'Button2')
        if ($answer -ne 'Yes')
        {
            return
        }
    }
    $script:operation = $action
    if ($action -ne 'scan')
    {
        $feedback.Text = $messages[$action]
        $feedback.ForeColor = $muted
        Set-Busy $true
    }
    $worker.Commands.Clear()
    if ($action -eq 'voice')
    {
        $null = $worker.AddCommand('Install-VoiceDriver')
    }
    else
    {
        $null = $worker.AddCommand('Invoke-Action').AddArgument($arguments)
    }
    $script:task = $worker.BeginInvoke()
}

function Update-Panel($status)
{
    $labels = @{connected = '已连接'; waiting = '等待蓝牙连接'; stopped = '已停止'}
    $connected = $status.bridge -eq 'connected'

    $script:port = $status.usb
    $script:nextRefresh = [DateTime]::UtcNow.AddSeconds(5)
    $usb.Text = if ($port) { "USB  ·  $port" } else { '请连接 USB 数据线' }
    $bridgeState.Text = $labels[$status.bridge]
    $bridgeState.ForeColor = if ($connected) { $accent } else { $muted }
    $toggle.Text = if ($status.bridge -eq 'stopped') { '启动桥接' } else { '停止桥接' }
    $toggle.Tag = if ($status.bridge -eq 'stopped') { 'start' } else { 'stop' }
    $firmware.Text = "内置固件  $($status.firmware)"
    $script:voiceReady = $status.voiceReady
    if ($voiceReady)
    {
        $script:voiceNotice = ''
    }
    $trayText = "Air Remote · $($bridgeState.Text)"
    if ($tray.Text -ne $trayText)
    {
        $tray.Text = $trayText
    }
    if ($status.message)
    {
        $script:lastStatus = $status.message
    }
    if ($status.voice -and !$status.message)
    {
        $feedback.Text = if ($voiceNotice) { $voiceNotice } else { $status.voice }
        $feedback.ForeColor = $muted
    }
    else
    {
        $feedback.Text = $lastStatus
    }
}

function Complete-Action
{
    $result = $null
    $answer = $null

    try
    {
        $result = $worker.EndInvoke($task)
        if ($worker.HadErrors)
        {
            throw $worker.Streams.Error[0].Exception
        }
        if ($operation -eq 'voice')
        {
            $script:voiceNotice = $result[0]
            $feedback.Text = $voiceNotice
            $script:nextRefresh = [DateTime]::UtcNow.AddSeconds(5)
        }
        else
        {
            Update-Panel $result[0]
        }
    }
    catch
    {
        $feedback.Text = $_.Exception.GetBaseException().Message
        if ($operation -eq 'voice')
        {
            $script:voiceNotice = $feedback.Text
        }
        else
        {
            $script:lastStatus = $feedback.Text
        }
        $feedback.ForeColor = [Drawing.Color]::Firebrick
        $script:nextRefresh = [DateTime]::UtcNow.AddSeconds(10)
    }
    finally
    {
        $script:task = $null
        $worker.Streams.ClearStreams()
        if ($operation -eq 'scan')
        {
            foreach ($item in $usbButtons)
            {
                $item.Enabled = [bool]$port
            }
        }
        else
        {
            Set-Busy $false
        }
    }
    if ($queuedAction)
    {
        $action = $queuedAction

        $script:queuedAction = ''
        if (!$exitRequested)
        {
            Invoke-PanelAction $action
        }

        return
    }
    if ($operation -eq 'prepare' -and $result -and $result[0].token -and !$exitRequested)
    {
        $answer = [Windows.Forms.MessageBox]::Show($form,
            "更新 $port 的应用固件至 $($result[0].firmware)？`n`n将先备份 NVS 并核对分区表。请保持 USB 连接。",
            '确认烧录', 'YesNo', 'Warning', 'Button2')
        if ($answer -eq 'Yes')
        {
            Invoke-PanelAction 'flash' $result[0].token
        }
    }
}

function Initialize-Panel
{
    $header = New-Label 'Codex Air Remote' 24 14 210
    $board = New-Label 'ESP32-C6-Touch-AMOLED-2.16' 24 47 295
    $ble = New-Label '蓝牙桥接' 24 100 140
    $clock = New-Label '时间和时区' 24 192 140
    $offset = New-Label 'UTC 偏移（分钟）' 197 192 170
    $update = New-Label '固件更新' 24 284 140

    $header.Font = $titleFont
    $board.ForeColor = $muted
    $offset.ForeColor = $muted
    $script:bridgeState = New-Label '正在检测…' 24 129 155
    $script:usb = New-Label '正在检测…' 24 221 165
    $script:firmware = New-Label '' 24 313 170
    $usb.ForeColor = $muted
    $firmware.ForeColor = $muted
    $script:zone = [Windows.Forms.NumericUpDown]::new()
    $zone.SetBounds(197, 225, 116, 34)
    $zone.Minimum = -720
    $zone.Maximum = 840
    $zone.Increment = 15
    $zone.Value = [int][DateTimeOffset]::Now.Offset.TotalMinutes
    $form.Controls.Add($zone)
    $scan = New-Button '扫描设备' 350 14 106 'scan'
    $connect = New-Button '连接开发板' 214 114 112 'connect'
    $script:toggle = New-Button '启动桥接' 344 114 112 'start'
    $sync = New-Button '同步时间' 344 217 112 'sync'
    $backup = New-Button '备份 NVS' 214 298 112 'backup'
    $flash = New-Button '烧录固件' 344 298 112 'prepare'
    $flash.BackColor = $accent
    $flash.ForeColor = $white
    $driver = New-Button '配置语音' 344 366 112 'voice'
    $script:buttons = @($scan, $connect, $toggle, $sync, $backup, $flash, $driver)
    $script:usbButtons = @($sync, $backup, $flash)
    $mic = New-Label '开发板麦克风' 24 367 170
    $vendor = [Windows.Forms.LinkLabel]::new()
    $vendor.Text = 'VB-Audio 官网'
    $vendor.SetBounds(214, 367, 122, 32)
    $vendor.TextAlign = 'MiddleCenter'
    $vendor.Add_LinkClicked({ Start-Process 'https://vb-audio.com/Cable/' })
    $form.Controls.Add($vendor)
    $script:feedback = New-Label '' 24 417 432
    $feedback.Height = 68
    $feedback.ForeColor = $muted
    $feedback.TextAlign = 'TopLeft'
    foreach ($y in 87, 179, 271, 361, 411)
    {
        $line = [Windows.Forms.Panel]::new()

        $line.SetBounds(24, $y, 432, 1)
        $line.BackColor = [Drawing.Color]::FromArgb(218, 227, 235)
        $form.Controls.Add($line)
    }
}

try
{
    try
    {
        $owned = $owner.WaitOne(0)
    }
    catch [Threading.AbandonedMutexException]
    {
        $owned = $true
    }
    if (!$owned)
    {
        return
    }
    $worker = [PowerShell]::Create()
    $worker.Runspace = [RunspaceFactory]::CreateRunspace()
    $worker.Runspace.ThreadOptions = 'ReuseThread'
    $worker.Runspace.Open()
    $null = $worker.AddScript({
        param($folder)
        $ErrorActionPreference = 'Stop'
        . (Join-Path $folder 'device.ps1')
        . (Join-Path $folder 'actions.ps1')
        . (Join-Path $folder 'voice-setup.ps1')
        Test-Bundle
    }, $false).AddArgument($hostPath)
    $null = $worker.Invoke()
    if ($worker.HadErrors)
    {
        throw $worker.Streams.Error[0].Exception
    }
    $form = [Windows.Forms.Form]::new()
    $trayIcon = [Drawing.Icon]::new((Join-Path $hostPath 'airremote.ico'))
    $form.Icon = $trayIcon
    $form.Text = 'Codex Air Remote'
    $form.Font = $uiFont
    $form.BackColor = $background
    $form.AutoScaleMode = 'Dpi'
    $form.ClientSize = [Drawing.Size]::new(480, 495)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.ShowInTaskbar = $false
    $form.Add_FormClosing({
        param($sender, $eventArgs)
        if (!$exitRequested -and $eventArgs.CloseReason -eq 'UserClosing')
        {
            $eventArgs.Cancel = $true
            $form.Hide()
        }
    })
    Initialize-Panel
    $tray = [Windows.Forms.NotifyIcon]::new()
    $tray.Icon = $trayIcon
    $tray.Text = 'Codex Air Remote'
    $tray.Add_MouseClick({
        param($sender, $eventArgs)
        if ($eventArgs.Button -eq 'Left')
        {
            Show-Panel
        }
    })
    $menu = [Windows.Forms.ContextMenuStrip]::new()
    $openItem = $menu.Items.Add('打开设备面板')
    $openItem.Add_Click({ Show-Panel })
    $settings = $menu.Items.Add('Windows 蓝牙设置')
    $settings.Add_Click({ Start-Process 'ms-settings:bluetooth' })
    $exitItem = $menu.Items.Add('退出 Air Remote')
    $exitItem.Add_Click({ $script:exitRequested = $true })
    $tray.ContextMenuStrip = $menu
    $tray.Visible = $true
    $timer = [Windows.Forms.Timer]::new()
    $timer.Interval = 200
    $timer.Add_Tick({
        if ($task -and $task.IsCompleted)
        {
            Complete-Action
        }
        if (!$task -and !$exitRequested -and $form.Visible -and [DateTime]::UtcNow -ge $nextRefresh)
        {
            Invoke-PanelAction 'scan'
        }
        if (!$task -and ($exitRequested -or !(Get-Process -Name ChatGPT -ErrorAction SilentlyContinue)))
        {
            $script:exitRequested = $true
            [Windows.Forms.Application]::ExitThread()
        }
    })
    $timer.Start()
    Invoke-PanelAction 'start'
    [Windows.Forms.Application]::Run()
}
finally
{
    if ($timer)
    {
        $timer.Dispose()
    }
    if ($tray)
    {
        $tray.Visible = $false
        $tray.Dispose()
    }
    if ($trayIcon)
    {
        $trayIcon.Dispose()
    }
    if ($menu)
    {
        $menu.Dispose()
    }
    if ($form)
    {
        $form.Dispose()
    }
    if ($worker)
    {
        $worker.Commands.Clear()
        $null = $worker.AddCommand('Stop-Bridge').Invoke()
        $worker.Runspace.Dispose()
        $worker.Dispose()
    }
    $uiFont.Dispose()
    $titleFont.Dispose()
    if ($owned)
    {
        $owner.ReleaseMutex()
    }
    $owner.Dispose()
}
