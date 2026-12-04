function Assert-PanelSaveIdle {
    if ((Test-ControllerRunLocked $script:data) -or
        ($script:model -and $script:model.state -ne 'stopped' -and (Get-OwnedProcess $script:model))) {
        throw '请先点「结束本轮」，等游戏退出后再切换存档。'
    }
    if ($script:launchProcess -and !$script:launchProcess.HasExited) {
        throw '游戏正在启动，请等它显示状态后结束这一轮。'
    }
}

function Set-SelectedSaveSlot([string]$SaveSlot) {
    Assert-PanelSaveIdle
    $next = Get-ControllerDataPath $script:root $SaveSlot
    if ($next -eq $script:data) { return }
    [IO.Directory]::CreateDirectory($next) | Out-Null
    Set-ControllerText (Join-Path $script:root 'data\active-slot.txt') $SaveSlot
    Set-PanelDataPath $SaveSlot
    $script:model = $null
    $script:drawOffset = 0
    $script:drawRows.Clear()
    $script:recentLines = @()
    $script:lastLogWrite = [DateTime]::MinValue
    $script:ui.ProgressChart.Children.Clear()
    $script:ui.ChartSpan.Text = ''
    $script:ui.DrawCount.ToolTip = $null
    Load-PanelOptions
    Update-Panel
    Update-DrawPanel -Force
}

function Refresh-ToolsSlots {
    $choices = @([pscustomobject]@{ Name='原存档'; Slot='' })
    $container = Join-Path $script:root 'data\slots'
    if ([IO.Directory]::Exists($container) -and
        !([IO.File]::GetAttributes($container) -band [IO.FileAttributes]::ReparsePoint)) {
        $choices += @(Get-ChildItem -LiteralPath $container -Directory -Filter 'slot-*' |
            Where-Object { !($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -and
                $_.Name -match '^slot-[\p{L}\p{Nd}][\p{L}\p{Nd}_-]{0,23}$' } |
            Sort-Object Name | ForEach-Object {
                [pscustomobject]@{ Name=$_.Name.Substring(5); Slot=$_.Name.Substring(5) }
            })
    }
    $script:toolsUi.ToolsSlots.ItemsSource = $choices
    $script:toolsUi.ToolsSlots.SelectedItem = $choices | Where-Object Slot -eq $script:saveSlot | Select-Object -First 1
    $script:toolsUi.ToolsCurrentSlot.Text = if ($script:saveSlot) { $script:saveSlot } else { '原存档' }
}

function Get-PanelBackups {
    $folder = Get-LocalBackupFolder $script:root
    if ([IO.Directory]::Exists($folder)) {
        Get-ChildItem -LiteralPath $folder -Directory -Filter 'backup-*' |
            Where-Object {
                !($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -and
                $_.Name -cmatch '^backup-[0-9]{8}-[0-9]{6}-[0-9]{3}-[a-f0-9]{4}$'
            } | Sort-Object Name -Descending
    }
}

function Update-PanelBackups {
    $script:toolsUi.BackupList.ItemsSource = @(Get-PanelBackups | ForEach-Object {
        [pscustomobject]@{
            Name = $_.Name
            Label = $_.CreationTime.ToString('yyyy-MM-dd HH:mm:ss.fff')
        }
    })
    $script:toolsUi.BackupList.SelectedIndex = 0
    $script:toolsUi.RestoreSave.IsEnabled = $script:toolsUi.BackupList.Items.Count -gt 0
}

function Restore-PanelBackup([string]$BackupName) {
    Assert-PanelSaveIdle
    $backup = Get-PanelBackups | Where-Object Name -ceq $BackupName | Select-Object -First 1
    if (!$backup) { throw '请选择控制台保存的备份。' }

    $slot = '恢复-' + [DateTime]::Now.ToString('MMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,4)
    Copy-LocalSave $backup.FullName (Get-ControllerDataPath $script:root $slot)
    Set-SelectedSaveSlot $slot
    Refresh-ToolsSlots
    return $slot
}

function Initialize-ControllerToolsWindow {
    [xml]$toolXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="存档与礼物" Width="610" Height="485" MinWidth="535" MinHeight="460"
        Background="#101721" WindowStartupLocation="CenterOwner"
        FontFamily="Microsoft YaHei UI" FontSize="14" ShowInTaskbar="False">
  <Window.Resources>
    <Style TargetType="Button"><Setter Property="Padding" Value="12,6"/><Setter Property="Margin" Value="0,8,8,0"/></Style>
    <Style TargetType="TextBox"><Setter Property="Padding" Value="5,3"/><Setter Property="Margin" Value="0,5,0,0"/></Style>
  </Window.Resources>
  <DockPanel Margin="20" LastChildFill="True">
    <TextBlock x:Name="ToolsNotice" DockPanel.Dock="Bottom" Foreground="#A8E5D0" Margin="1,12,0,0" TextWrapping="Wrap" MinHeight="28"/>
    <TabControl Background="#F3F6F9" Padding="10">
      <TabItem Header="存档">
        <StackPanel Margin="12">
          <TextBlock Text="当前存档" FontWeight="SemiBold"/>
          <TextBlock x:Name="ToolsCurrentSlot" FontSize="22" Margin="0,3,0,14"/>
          <TextBlock Text="每个存档各自保存游戏进度、设置和出货记录。" TextWrapping="Wrap"/>
          <ComboBox x:Name="ToolsSlots" MaxDropDownHeight="150" Margin="0,14,0,0" DisplayMemberPath="Name"/>
          <Button x:Name="ToolsSwitch" HorizontalAlignment="Left" Content="切换到所选存档"/>
          <TextBlock Text="新存档名称" Margin="0,18,0,0" FontWeight="SemiBold"/>
          <TextBox x:Name="ToolsNewSlot" MaxLength="24" AutomationProperties.Name="新存档名称"/>
          <Button x:Name="ToolsCreate" HorizontalAlignment="Left" Content="创建并切换"/>
        </StackPanel>
      </TabItem>
      <TabItem Header="备份">
        <StackPanel Margin="12">
          <TextBlock Text="先结束本轮。备份会保存游戏进度和本档设置。" TextWrapping="Wrap"/>
          <Button x:Name="BackupSave" Content="备份当前档" HorizontalAlignment="Left"/>
          <TextBlock Text="选择要恢复的备份" Margin="0,18,0,0" FontWeight="SemiBold"/>
          <ComboBox x:Name="BackupList" DisplayMemberPath="Label" MaxDropDownHeight="150" Margin="0,6,0,0"/>
          <Button x:Name="RestoreSave" Content="恢复所选备份" HorizontalAlignment="Left"/>
          <TextBlock Text="恢复后会直接切到恢复档。之前的存档可在「存档」列表切回。" TextWrapping="Wrap" Margin="0,12,0,0"/>
        </StackPanel>
      </TabItem>
      <TabItem Header="礼物">
        <Grid Margin="12">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <TextBlock Text="启动游戏并回到主页。粘贴玩家公开分享的礼物代码，每行一个，也可以导入 UTF-8 TXT。领取数量由游戏的每日限额决定。" TextWrapping="Wrap"/>
          <TextBox x:Name="ToolsGifts" Grid.Row="1" AcceptsReturn="True" MaxLength="40000" Margin="0,10,0,1"
                   TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" AutomationProperties.Name="礼物代码清单"/>
          <StackPanel Grid.Row="2" Orientation="Horizontal">
            <Button x:Name="ToolsLoadGifts" Content="导入 TXT"/>
            <Button x:Name="ToolsSendGifts" Content="按清单领取"/>
          </StackPanel>
        </Grid>
      </TabItem>
    </TabControl>
  </DockPanel>
</Window>
'@
    $script:toolsWindow = [Windows.Markup.XamlReader]::Load([Xml.XmlNodeReader]::new($toolXaml))
    $script:toolsUi = @{}
    foreach ($name in @('ToolsNotice','ToolsCurrentSlot','ToolsSlots','ToolsSwitch','ToolsNewSlot','ToolsCreate',
        'ToolsGifts','ToolsLoadGifts','ToolsSendGifts','BackupSave','BackupList','RestoreSave')) {
        $script:toolsUi[$name] = $script:toolsWindow.FindName($name)
    }
    Refresh-ToolsSlots
    $script:toolsUi.ToolsSwitch.Add_Click({
        try {
            $choice = $script:toolsUi.ToolsSlots.SelectedItem
            if (!$choice) { throw '请先选择一个存档。' }
            Set-SelectedSaveSlot $choice.Slot
            Refresh-ToolsSlots
            $script:toolsUi.ToolsNotice.Text = "当前存档：$($choice.Name)"
        } catch { $script:toolsUi.ToolsNotice.Text = $_.Exception.Message }
    })
    $script:toolsUi.ToolsCreate.Add_Click({
        try {
            $name = $script:toolsUi.ToolsNewSlot.Text.Trim()
            if (!$name -or $name -eq '原存档') { throw '请填写一个新存档名称。' }
            if ([IO.Directory]::Exists((Get-ControllerDataPath $script:root $name))) {
                throw '此名称已有存档，请从列表切换。'
            }
            Set-SelectedSaveSlot $name
            Refresh-ToolsSlots
            $script:toolsUi.ToolsNewSlot.Clear()
            $script:toolsUi.ToolsNotice.Text = "已创建并选中 $name。"
        } catch { $script:toolsUi.ToolsNotice.Text = $_.Exception.Message }
    })
    Update-PanelBackups
    $script:toolsUi.BackupSave.Add_Click({
        try {
            Assert-PanelSaveIdle
            $null = New-LocalSaveBackup $script:root $script:data
            Update-PanelBackups
            $script:toolsUi.ToolsNotice.Text = '已备份当前游戏进度和设置。'
        } catch { $script:toolsUi.ToolsNotice.Text = $_.Exception.Message }
    })
    $script:toolsUi.RestoreSave.Add_Click({
        try {
            $slot = Restore-PanelBackup $script:toolsUi.BackupList.SelectedItem.Name
            $script:toolsUi.ToolsNotice.Text = "已恢复并切换到 $slot。"
        } catch { $script:toolsUi.ToolsNotice.Text = $_.Exception.Message }
    })
    $script:toolsUi.ToolsLoadGifts.Add_Click({
        try {
            $file = [Microsoft.Win32.OpenFileDialog]::new()
            $file.Filter = '文本清单 (*.txt)|*.txt'
            if ($file.ShowDialog($script:toolsWindow)) {
                if ([IO.FileInfo]::new($file.FileName).Length -gt 160000) { throw '礼物清单太大。' }
                $text = [IO.File]::ReadAllText($file.FileName, [Text.UTF8Encoding]::new($false,$true))
                $codes = @(Get-SharedGiftCodes $text)
                if (!$codes.Count) { throw '清单中没有礼物代码。' }
                $script:toolsUi.ToolsGifts.Text = $codes -join [Environment]::NewLine
                $script:toolsUi.ToolsNotice.Text = "已读入 $($codes.Count) 个不同代码。"
            }
        } catch { $script:toolsUi.ToolsNotice.Text = $_.Exception.Message }
    })
    $script:toolsUi.ToolsSendGifts.Add_Click({
        try {
            $codes = @(Get-SharedGiftCodes $script:toolsUi.ToolsGifts.Text)
            if (!$codes.Count) { throw '请先填写礼物代码。' }
            $current = Read-PanelJson $script:stateFile
            if (!$current -or $current.state -eq 'stopped' -or $current.controllerVersion -ne '1.2.1' -or
                !(Get-OwnedProcess $current) -or !(Get-OwnedProcess $current -Browser)) {
                throw '请先在这个存档启动新版游戏，等主页加载后再领取。'
            }
            if ($current.giftRequestId -notmatch '^[a-f0-9]{32}$') { throw '礼物批次尚未就绪，请稍后再试。' }
            $job = Join-Path $script:data "gift-$($current.giftRequestId).request"
            if ([IO.File]::Exists($job)) { throw '已有一批礼物正在处理。' }
            Write-PanelRequest $script:pauseFile
            Set-ControllerText $job ($codes -join [Environment]::NewLine)
            Set-Notice '已请求暂停抽卡并领取礼物。请在运行记录查看结果。'
            $script:toolsWindow.Close()
        } catch { $script:toolsUi.ToolsNotice.Text = $_.Exception.Message }
    })
}
