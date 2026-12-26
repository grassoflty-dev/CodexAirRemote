Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class AirRemoteWindow
{
    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern IntPtr GetAncestor(IntPtr window, uint flags);
}
"@

$dictationLabels = @{
    Start = @('听写', '聽寫', 'Dictate')
    Send = @('转录并发送', '轉錄並傳送', '轉錄並發送', 'Transcribe and send')
    Cancel = @('取消听写', '取消聽寫', 'Cancel dictation')
}

function Find-DictationButton($window, [string] $operation)
{
    $names = foreach ($name in $dictationLabels[$operation])
    {
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $name)
    }
    $byName = [Windows.Automation.OrCondition]::new([Windows.Automation.Condition[]]$names)
    $button = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::Button)
    $filter = [Windows.Automation.AndCondition]::new($byName, $button)
    $matches = @($window.FindAll([Windows.Automation.TreeScope]::Descendants, $filter) |
        Where-Object { $_.Current.IsEnabled -and !$_.Current.IsOffscreen })

    if ($matches.Count -eq 1)
    {
        return $matches[0]
    }
}

# 只检查听写按钮所在的输入区。编辑器获得焦点时会附加 ProseMirror-focused 类名。
function Find-DictationEditor($button)
{
    $walker = [Windows.Automation.TreeWalker]::ControlViewWalker
    $composer = $walker.GetParent($button)
    $filter = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::Edit)
    $editors = @()

    if (!$composer)
    {
        return
    }
    $editors = @($composer.FindAll([Windows.Automation.TreeScope]::Descendants, $filter) |
        Where-Object {
            $_.Current.IsEnabled -and !$_.Current.IsOffscreen -and
            ($_.Current.ClassName -split '\s+') -contains 'ProseMirror'
        })
    if ($editors.Count -eq 1)
    {
        return $editors[0]
    }
}

# 只操作当前前台的 Codex 会话，避免把录音送到其他窗口或覆盖已有草稿。
function Get-DictationWindow([string] $title)
{
    $foreground = [AirRemoteWindow]::GetForegroundWindow()
    $handle = [AirRemoteWindow]::GetAncestor($foreground, 2)
    $window = $null
    $desktop = $null
    $filter = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::AutomationIdProperty, 'RootWebArea')
    $documents = @()

    if ($handle -eq [IntPtr]::Zero)
    {
        throw '未找到前台窗口，请打开目标 Codex 会话。'
    }
    # Electron 的渲染子窗口也可能获得焦点，按 GA_ROOT 找到所属的桌面窗口。
    $window = [Windows.Automation.AutomationElement]::FromHandle($handle)
    $desktop = Get-Process -Id $window.Current.ProcessId
    if ($desktop.Path -ne (Join-Path $root 'ChatGPT.exe'))
    {
        throw '请将 Codex 桌面窗口置于前台，再发送录音。'
    }
    $documents = @($window.FindAll([Windows.Automation.TreeScope]::Descendants, $filter) |
        Where-Object { !$_.Current.IsOffscreen })
    if (!$title -or $documents.Count -ne 1 -or $documents[0].Current.Name -cne $title)
    {
        throw '请在桌面端打开与开发板相同的会话，等输入框加载完成后再发送。'
    }

    return $documents[0]
}

function Invoke-DesktopDictation([string] $title, [byte[]] $pcm)
{
    $window = $null
    $windowId = $null
    $desktopExe = Join-Path $root 'ChatGPT.exe'
    $editor = $null
    $start = $null
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $cancel = $null
    $recordingId = $null
    $sent = $false

    if (![CablePlayback]::Available())
    {
        throw '请先安装 VB-CABLE 并在 Codex 中选用 CABLE Output。'
    }
    do
    {
        $window = Get-DictationWindow $title
        $start = Find-DictationButton $window 'Start'
        if (Find-DictationButton $window 'Cancel')
        {
            throw '桌面正在听写。请先结束当前听写，再从开发板发送。'
        }
        if ($start)
        {
            $editor = Find-DictationEditor $start
            if ($editor)
            {
                break
            }
        }
        Start-Sleep -Milliseconds 150
    } while ($clock.ElapsedMilliseconds -lt 2500)
    if (!$start)
    {
        throw '未找到可用的“听写”按钮。请清空输入框，等待回答结束后再发送。'
    }
    if (!$editor)
    {
        throw '无法识别听写按钮旁的输入框。请重新打开目标会话。'
    }
    $windowId = $window.GetRuntimeId() -join '.'
    $draft = $editor.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value
    if (![string]::IsNullOrWhiteSpace($draft))
    {
        throw '请先处理输入框中的草稿。'
    }
    try
    {
        $start.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        $clock.Restart()
        do
        {
            Start-Sleep -Milliseconds 100
            $cancel = Find-DictationButton $window 'Cancel'
        } while (!$cancel -and $clock.ElapsedMilliseconds -lt 3000)
        if (!$cancel)
        {
            throw '桌面听写未启动，请检查麦克风权限。'
        }
        $recordingId = $cancel.GetRuntimeId() -join '.'
        $clock.Restart()
        while (![CablePlayback]::IsCapturing($desktopExe) -and $clock.ElapsedMilliseconds -lt 3000)
        {
            Start-Sleep -Milliseconds 100
        }
        if (![CablePlayback]::IsCapturing($desktopExe))
        {
            throw '请在 Codex 麦克风设置中选择 CABLE Output。'
        }
        [CablePlayback]::Play($pcm)
        Start-Sleep -Milliseconds 300
        $active = Get-DictationWindow $title
        $cancel = Find-DictationButton $active 'Cancel'
        $send = Find-DictationButton $active 'Send'
        if (![CablePlayback]::IsCapturing($desktopExe) -or !$send -or !$cancel -or !$recordingId -or
            ($cancel.GetRuntimeId() -join '.') -ne $recordingId -or
            ($active.GetRuntimeId() -join '.') -ne $windowId)
        {
            throw '听写会话已变化，已停止发送。'
        }
        $send.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        $sent = $true
    }
    finally
    {
        if (!$sent -and $recordingId)
        {
            try
            {
                $cancel = Find-DictationButton $window 'Cancel'
                if ($cancel -and ($cancel.GetRuntimeId() -join '.') -eq $recordingId)
                {
                    $cancel.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
                }
            }
            catch
            {
                Write-Warning '桌面听写已结束或无法取消。'
            }
        }
    }
}
