function Get-WifiCommand([string] $ssid, [string] $password)
{
    $nameBytes = [Text.Encoding]::UTF8.GetBytes($ssid)
    $passBytes = [Text.Encoding]::UTF8.GetBytes($password)

    if ($nameBytes.Length -lt 1 -or $nameBytes.Length -gt 32 -or $nameBytes -contains 0)
    {
        throw 'Wi-Fi 名称须为 1 至 32 字节。'
    }
    if ($passBytes.Length -lt 8 -or $passBytes.Length -gt 63 -or $passBytes -contains 0)
    {
        throw 'Wi-Fi 密码须为 8 至 63 字节。'
    }
    $nameHex = [BitConverter]::ToString($nameBytes).Replace('-', '').ToLowerInvariant()
    $passHex = [BitConverter]::ToString($passBytes).Replace('-', '').ToLowerInvariant()

    return "AR1W $nameHex $passHex"
}

function Show-WifiDialog([string] $port, [string] $ssid)
{
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $dialog = [Windows.Forms.Form]::new()
    $name = [Windows.Forms.TextBox]::new()
    $password = [Windows.Forms.TextBox]::new()
    $save = [Windows.Forms.Button]::new()
    $cancel = [Windows.Forms.Button]::new()
    $font = [Drawing.Font]::new('Microsoft YaHei UI', 10)

    try
    {
        $dialog.Text = "开发板 Wi-Fi · $port"
        $dialog.Font = $font
        $dialog.AutoScaleMode = 'Dpi'
        $dialog.StartPosition = 'CenterScreen'
        $dialog.FormBorderStyle = 'FixedDialog'
        $dialog.ClientSize = [Drawing.Size]::new(390, 255)
        $dialog.MaximizeBox = $false
        $dialog.MinimizeBox = $false
        $dialog.TopMost = $true
        $dialog.ShowInTaskbar = $false
        $dialog.BackColor = [Drawing.Color]::White
        $labels = @('Wi-Fi 名称', '密码', '仅写入开发板，当前 Codex 功能使用蓝牙。')
        for ($i = 0; $i -lt $labels.Count; $i++)
        {
            $label = [Windows.Forms.Label]::new()

            $label.Text = $labels[$i]
            $label.SetBounds(20, 12 + $i * 68, 350, 26)
            $dialog.Controls.Add($label)
        }
        $name.Text = $ssid
        $name.SetBounds(20, 38, 350, 30)
        $password.SetBounds(20, 106, 350, 30)
        $password.UseSystemPasswordChar = $true
        $save.Text = '写入开发板'
        $save.SetBounds(245, 194, 125, 38)
        $save.DialogResult = 'OK'
        $cancel.Text = '取消'
        $cancel.SetBounds(137, 194, 94, 38)
        $cancel.DialogResult = 'Cancel'
        $dialog.Controls.AddRange(@($name, $password, $cancel, $save))
        $dialog.AcceptButton = $save
        $dialog.CancelButton = $cancel
        $dialog.ActiveControl = $name
        if ($dialog.ShowDialog() -eq 'OK')
        {
            return Get-WifiCommand $name.Text $password.Text
        }
    }
    finally
    {
        $password.Clear()
        $dialog.Dispose()
        $font.Dispose()
    }
}

function Set-BoardWifi([string] $port, [string] $ssid)
{
    $ready = Invoke-Board $port 0 $false
    $command = Show-WifiDialog $port $ssid

    if (!$command)
    {
        return '已取消 Wi-Fi 配置。'
    }
    if ((Get-UsbPort) -ne $port)
    {
        throw 'USB 设备已变化，请重新扫描。'
    }
    $null = Invoke-Board $port 0 $false $command $ready

    return 'Wi-Fi 配置已保存到开发板。'
}
