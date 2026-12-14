param(
    [datetime]$PayPeriodAnchor = [datetime]::new(2026, 11, 8)
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework

$culture = [Globalization.CultureInfo]::GetCultureInfo('en-US')
$timeFormats = [string[]]@('h:mm tt', 'h:mm:ss tt', 'H:mm', 'H:mm:ss')
$dataPath = Join-Path $env:LOCALAPPDATA 'EarningsClock\settings.xml'
$state = @{
    Rate = [decimal]0
    Compact = $false
    Shifts = @{}
    Carry = @{}
}
if (Test-Path -LiteralPath $dataPath) {
    $state = Import-Clixml -LiteralPath $dataPath
}

function Get-PeriodStart([datetime]$Date, [datetime]$Anchor) {
    $offset = [int](($Date.Date - $Anchor.Date).Days % 14)
    return $Date.Date.AddDays(-(($offset + 14) % 14))
}

function Get-ShiftTotals($Shift, [datetime]$Now) {
    $end = $Now
    if ($Shift.End) { $end = $Shift.End }
    $end = [datetime][math]::Min($end.Ticks, $Shift.Start.Date.AddDays(1).Ticks)
    $workedTicks = $end.Ticks - $Shift.Start.Ticks
    foreach ($pause in $Shift.Pauses) {
        $pauseStart = [math]::Max($Shift.Start.Ticks, $pause.Start.Ticks)
        $pauseEnd = [math]::Min($end.Ticks, $pause.End.Ticks)
        $workedTicks -= [math]::Max(0L, $pauseEnd - $pauseStart)
    }
    $seconds = [math]::Max(0.0, [math]::Floor($workedTicks / [timespan]::TicksPerSecond))
    return @{ Seconds = $seconds; Money = ([decimal]$seconds / 3600) * $Shift.Rate }
}

function Save-State($NextState) {
    $directory = Split-Path -Parent $dataPath
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    $temporaryPath = Join-Path $directory ([guid]::NewGuid().ToString() + '.tmp')
    try {
        Export-Clixml -InputObject $NextState -LiteralPath $temporaryPath
        Move-Item -LiteralPath $temporaryPath -Destination $dataPath -Force
    } finally {
        if (Test-Path -LiteralPath $temporaryPath) {
            Remove-Item -LiteralPath $temporaryPath
        }
    }
}

[xml]$layout = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        Title="Earnings Clock" Width="370" SizeToContent="Height"
        ResizeMode="NoResize" WindowStartupLocation="CenterScreen"
        Background="#111C1A" Foreground="#F1F7F4" FontFamily="Segoe UI" FontSize="14">
  <Window.Resources>
    <Style TargetType="TextBox">
      <Setter Property="Height" Value="30" />
      <Setter Property="Padding" Value="6,3" />
    </Style>
    <Style TargetType="Button">
      <Setter Property="Padding" Value="13,6" />
      <Setter Property="Margin" Value="0,0,8,0" />
      <Setter Property="Background" Value="#BCEBCF" />
      <Setter Property="Foreground" Value="#16382C" />
      <Setter Property="FontWeight" Value="SemiBold" />
      <Setter Property="Cursor" Value="Hand" />
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Name="Pill" Background="{TemplateBinding Background}" CornerRadius="16"
                    Padding="{TemplateBinding Padding}" BorderThickness="2" BorderBrush="Transparent">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="True" />
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Pill" Property="BorderBrush" Value="#62AA8C" />
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Pill" Property="BorderBrush" Value="#26674F" />
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Pill" Property="Opacity" Value="0.75" />
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Pill" Property="Opacity" Value="0.45" />
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="EditButton" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Margin" Value="10,0,0,0" />
      <Setter Property="Padding" Value="0" />
      <Setter Property="Width" Value="32" />
      <Setter Property="Height" Value="32" />
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets" />
      <Setter Property="Background" Value="#2D443A" />
      <Setter Property="Foreground" Value="#BCEBCF" />
    </Style>
  </Window.Resources>
  <StackPanel Name="Panel" Margin="22">
    <DockPanel Name="Header" LastChildFill="True">
      <Button Name="Mode" DockPanel.Dock="Right" Content="Float" Margin="0" Background="#DCD2F4" Foreground="#3D305B" />
      <TextBlock Name="TitleText" Text="Earnings Clock" FontSize="18" FontWeight="SemiBold" />
    </DockPanel>
    <Border Background="#1B2B27" CornerRadius="10" Padding="12" Margin="0,10,0,0">
      <StackPanel>
        <TextBlock Text="Estimated gross today" Foreground="#B5CAC2" />
        <TextBlock Name="Amount" FontSize="28" Foreground="#94F0BD" TextWrapping="Wrap" />
        <TextBlock Name="Elapsed" Foreground="#B5CAC2" />
        <TextBlock Name="WeeklyRemaining" FontSize="12" Foreground="#B5CAC2" Margin="0,4,0,0" />
        <TextBlock Text="Estimated gross this pay period" Foreground="#B5CAC2" Margin="0,8,0,0" />
        <TextBlock Name="PeriodAmount" FontSize="23" Foreground="#94F0BD" TextWrapping="Wrap" />
        <TextBlock Name="PeriodDates" Foreground="#B5CAC2" />
      </StackPanel>
    </Border>
    <StackPanel Name="Settings">
      <Border Background="#182622" BorderBrush="#354841" BorderThickness="1" CornerRadius="12" Margin="0,14,0,10" Padding="12,4">
        <StackPanel>
          <Border Padding="0,7" BorderBrush="#354841" BorderThickness="0,0,0,1">
            <DockPanel>
              <Button Name="EditPeriod" DockPanel.Dock="Right" Style="{StaticResource EditButton}" ToolTip="Edit pay period"
                      AutomationProperties.Name="Edit pay period" Content="&#xE70F;" />
              <StackPanel VerticalAlignment="Center">
                <TextBlock Text="Pay period" FontSize="12" Foreground="#B5CAC2" />
                <TextBlock Name="ValuePeriod" FontWeight="SemiBold" TextWrapping="Wrap" />
              </StackPanel>
            </DockPanel>
          </Border>
          <Border Padding="0,7" BorderBrush="#354841" BorderThickness="0,0,0,1">
            <DockPanel>
              <Button Name="EditRate" DockPanel.Dock="Right" Style="{StaticResource EditButton}" ToolTip="Edit hourly rate"
                      AutomationProperties.Name="Edit hourly rate" Content="&#xE70F;" />
              <StackPanel VerticalAlignment="Center">
                <TextBlock Text="Hourly rate" FontSize="12" Foreground="#B5CAC2" />
                <TextBlock Name="ValueRate" FontWeight="SemiBold" TextWrapping="Wrap" />
              </StackPanel>
            </DockPanel>
          </Border>
          <Border Padding="0,7" BorderBrush="#354841" BorderThickness="0,0,0,1">
            <DockPanel>
              <Button Name="EditClockIn" DockPanel.Dock="Right" Style="{StaticResource EditButton}" ToolTip="Edit today's clock-in"
                      AutomationProperties.Name="Edit today's clock-in" Content="&#xE70F;" />
              <StackPanel VerticalAlignment="Center">
                <TextBlock Text="Today's clock-in" FontSize="12" Foreground="#B5CAC2" />
                <TextBlock Name="ValueClockIn" FontWeight="SemiBold" TextWrapping="Wrap" />
              </StackPanel>
            </DockPanel>
          </Border>
          <Border Padding="0,7" >
            <DockPanel>
              <Button Name="EditCarryValue" DockPanel.Dock="Right" Style="{StaticResource EditButton}" ToolTip="Edit hours already worked"
                      AutomationProperties.Name="Edit hours already worked" Content="&#xE70F;" />
              <StackPanel VerticalAlignment="Center">
                <TextBlock Text="Hours already worked" FontSize="12" Foreground="#B5CAC2" />
                <TextBlock Name="ValueCarryValue" FontWeight="SemiBold" TextWrapping="Wrap" />
              </StackPanel>
            </DockPanel>
          </Border>
        </StackPanel>
      </Border>
      <Border Name="Editor" Visibility="Collapsed" Background="#24362F" CornerRadius="10" Padding="12" Margin="0,0,0,10">
        <StackPanel>
          <TextBlock Name="EditTitle" FontWeight="SemiBold" />
          <TextBlock Name="EditHint" Foreground="#B5CAC2" TextWrapping="Wrap" Margin="0,4,0,8" />
          <TextBox Name="EditInput" AutomationProperties.LabeledBy="{Binding ElementName=EditTitle}" />
          <StackPanel Orientation="Horizontal" Margin="0,8,0,0">
            <Button Name="Save" Content="_Save" />
            <Button Name="Cancel" Content="_Cancel" Background="#DCD2F4" Foreground="#3D305B" />
          </StackPanel>
        </StackPanel>
      </Border>
      <StackPanel Orientation="Horizontal">
        <Button Name="Stop" Content="S_top today" Background="#F3D6DE" Foreground="#502C37" />
        <Button Name="UndoStop" Content="_Undo stop" Background="#DCD2F4" Foreground="#3D305B" Visibility="Collapsed" />
      </StackPanel>
    </StackPanel>
    <TextBlock Name="Status" Foreground="#B5CAC2" TextWrapping="Wrap" Margin="0,8,0,0" />
  </StackPanel>
</Window>
"@

$window = [Windows.Markup.XamlReader]::Load([System.Xml.XmlNodeReader]::new($layout))
$ui = @{}
foreach ($name in ('Panel Mode TitleText Amount Elapsed WeeklyRemaining PeriodAmount PeriodDates Settings Editor EditTitle EditHint EditInput Save Cancel Stop EditPeriod ValuePeriod EditRate ValueRate EditClockIn ValueClockIn EditCarryValue ValueCarryValue UndoStop Status' -split ' ')) {
    $ui[$name] = $window.FindName($name)
}

function Read-Number([string]$Text, [string]$Label) {
    [decimal]$number = 0
    if (-not [decimal]::TryParse($Text, 'Currency', $culture, [ref]$number) -or
        $number -lt 0 -or $number -gt 1000000000) {
        throw "Enter a value from 0 to 1 billion for $Label."
    }
    return $number
}

function Read-PriorHours([string]$Text) {
    if ($Text.Trim() -notmatch '^(?<Hours>[0-9]{1,5}):(?<Minutes>[0-5][0-9])$') {
        throw 'Enter hours and minutes as H:MM, such as 58:48.'
    }
    return [decimal]$Matches.Hours + ([decimal]$Matches.Minutes / 60)
}

function Sync-Settings([datetime]$Now) {
    $anchor = if ($state.PayPeriodAnchor) { $state.PayPeriodAnchor } else { $PayPeriodAnchor }
    $period = (Get-PeriodStart $Now $anchor).ToString('yyyy-MM-dd')
    $shift = $state.Shifts[$Now.ToString('yyyy-MM-dd')]
    $carry = $state.Carry[$period]
    $script:editValues = @{
        Period = $anchor.ToString('yyyy-MM-dd')
        Rate = if ($state.Rate -or $state.ContainsKey('RateConfigured')) { $state.Rate.ToString($culture) } else { '' }
        ClockIn = if ($shift) { $shift.Start.ToString('h:mm:ss tt', $culture) } else { '' }
        CarryValue = ''
    }
    $ui.ValuePeriod.Text = $ui.PeriodDates.Text
    $ui.ValueRate.Text = if ($editValues.Rate) { $state.Rate.ToString('C2', $culture) + ' / hr' } else { 'Set hourly rate' }
    $ui.ValueClockIn.Text = if ($editValues.ClockIn) { $editValues.ClockIn } else { 'Set clock-in' }
    $ui.ValueCarryValue.Text = '0:00'
    if ($carry -and $carry.Unit -eq 0) {
        $minutes = [long][math]::Round($carry.Value * 60)
        $editValues.CarryValue = '{0}:{1:00}' -f [math]::Floor($minutes / 60), ($minutes % 60)
        $ui.ValueCarryValue.Text = $editValues.CarryValue
    } elseif ($carry) {
        $ui.ValueCarryValue.Text = $carry.Value.ToString('C2', $culture) + ' saved'
    }
}

function Close-Editor {
    $script:editingField = $null
    $ui.Editor.Visibility = 'Collapsed'
}

function Format-RemainingTime([double]$TargetHours, [double]$WorkedSeconds) {
    $remaining = [timespan]::FromSeconds([math]::Max(0, ($TargetHours * 3600) - $WorkedSeconds))
    return '{0}h {1:00}m {2:00}s' -f [math]::Floor($remaining.TotalHours), $remaining.Minutes, $remaining.Seconds
}

function Update-Earnings([datetime]$Now = [datetime]::Now) {
    $today = $Now.ToString('yyyy-MM-dd')
    $dayChanged = $today -ne $script:formDay
    if ($dayChanged) {
        $script:formDay = $today
        Close-Editor
        $ui.Status.Text = ''
    }
    $shift = $state.Shifts[$today]
    $daily = @{ Seconds = 0; Money = [decimal]0 }
    if ($shift) { $daily = Get-ShiftTotals $shift $Now }
    $ui.Amount.Text = $daily.Money.ToString('C2', $culture)
    $ui.Elapsed.Text = [timespan]::FromSeconds($daily.Seconds).ToString('hh\:mm\:ss')
    if ($shift -and $shift.End) { $ui.Elapsed.Text += ' stopped' }
    elseif ($shift -and $shift.Start -gt $Now) { $ui.Elapsed.Text += ' waiting for clock-in' }
    elseif ($shift) { $ui.Elapsed.Text += ' elapsed' }
    else { $ui.Elapsed.Text += ' no clock-in today' }
    $ui.Stop.Content = if ($shift -and $shift.End) { '_Resume' } else { 'S_top today' }
    $ui.UndoStop.Visibility = if ($shift -and $shift.End -and $shift.End -le $Now) { 'Visible' } else { 'Collapsed' }
    $ui.Stop.IsEnabled = [bool]($shift -and $shift.Start -le $Now -and
        (-not $shift.End -or $shift.End -le $Now))

    $anchor = if ($state.PayPeriodAnchor) { $state.PayPeriodAnchor } else { $PayPeriodAnchor }
    $start = Get-PeriodStart $Now $anchor
    $end = $start.AddDays(13)
    $ui.PeriodDates.Text = $start.ToString('MMM d', $culture) + ' - ' + $end.ToString('MMM d, yyyy', $culture)
    if ($dayChanged) { Sync-Settings $Now }
    [decimal]$total = 0
    $priorSeconds = 0
    $carry = $state.Carry[$start.ToString('yyyy-MM-dd')]
    if ($carry) {
        $total = $carry.Value
        if ($carry.Unit -eq 0) {
            $priorSeconds = [math]::Round($carry.Value * 3600)
            $total *= $state.Rate
        }
    }
    for ($date = $start; $date -le $Now.Date; $date = $date.AddDays(1)) {
        $entry = $state.Shifts[$date.ToString('yyyy-MM-dd')]
        if ($entry) { $total += (Get-ShiftTotals $entry $Now).Money }
    }
    $ui.PeriodAmount.Text = $total.ToString('C2', $culture)
    $targetHours = if ($priorSeconds -le (40 * 3600)) { 40 } else { 80 }
    $ui.WeeklyRemaining.Text = (Format-RemainingTime $targetHours ($priorSeconds + $daily.Seconds)) + ' left this week'
}

function Set-Compact([bool]$Compact) {
    if ($Compact) {
        $ui.Settings.Visibility = 'Collapsed'
        $ui.PeriodDates.Visibility = 'Visible'
        $window.WindowStyle = 'None'
        $window.Topmost = $true
        $window.Width = 270
        $ui.Panel.Margin = [Windows.Thickness]::new(10)
        $ui.Mode.Content = 'Expand'
        $ui.TitleText.Text = 'Earnings'
        $ui.Status.Visibility = 'Collapsed'
    } else {
        $ui.Settings.Visibility = 'Visible'
        $ui.PeriodDates.Visibility = 'Collapsed'
        $window.WindowStyle = 'SingleBorderWindow'
        $window.Topmost = $false
        $window.Width = 370
        $ui.Panel.Margin = [Windows.Thickness]::new(22)
        $ui.Mode.Content = 'Float'
        $ui.TitleText.Text = 'Earnings Clock'
        $ui.Status.Visibility = 'Visible'
    }
    if ($window.IsLoaded) {
        $area = [Windows.SystemParameters]::WorkArea
        $window.Left = [math]::Max($area.Left, [math]::Min($window.Left, $area.Right - $window.Width))
        $window.UpdateLayout()
        $window.Top = [math]::Max($area.Top, [math]::Min($window.Top, $area.Bottom - $window.ActualHeight))
    }
}

$editFields = @{
    Period = @{ Label = 'Pay period'; Hint = 'Enter the first day of any pay period as YYYY-MM-DD. The cycle repeats every 14 days.' }
    Rate = @{ Label = 'Hourly rate'; Hint = 'Enter your hourly rate.' }
    ClockIn = @{ Label = "Today's clock-in"; Hint = 'Enter a time such as 8:50 AM or 08:50.' }
    CarryValue = @{ Label = 'Hours already worked'; Hint = 'Enter hours and minutes, such as 58:48. Leave out time already counted by this clock.' }
}
foreach ($field in $editFields.Keys) {
    $button = $ui["Edit$field"]
    $button.Tag = $field
    $button.Add_Click({
        param($sender, $eventArgs)
        Update-Earnings
        $script:editingField = [string]$sender.Tag
        $ui.EditTitle.Text = 'Edit ' + $editFields[$editingField].Label
        $ui.EditHint.Text = $editFields[$editingField].Hint
        $ui.EditInput.Text = $editValues[$editingField]
        $ui.Status.Text = ''
        $ui.Editor.Visibility = 'Visible'
        $ui.EditInput.BringIntoView()
        $ui.EditInput.Focus() | Out-Null
        $ui.EditInput.SelectAll()
    })
}
$ui.Cancel.Add_Click({
    $button = $ui["Edit$editingField"]
    Close-Editor
    $ui.Status.Text = ''
    $button.Focus() | Out-Null
})
$ui.EditInput.Add_KeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.Key -eq 'Enter') {
        $ui.Save.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        $eventArgs.Handled = $true
    } elseif ($eventArgs.Key -eq 'Escape') {
        $ui.Cancel.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        $eventArgs.Handled = $true
    }
})
$ui.Save.Add_Click({
    try {
        $now = [datetime]::Now
        Update-Earnings $now
        if (-not $editingField) { return }
        $text = $ui.EditInput.Text.Trim()
        $today = $now.ToString('yyyy-MM-dd')
        $shift = $state.Shifts[$today]
        $next = $state.Clone()
        switch ($editingField) {
            Period {
                [datetime]$date = [datetime]::MinValue
                if (-not [datetime]::TryParseExact($text, 'yyyy-MM-dd', $culture, 'None', [ref]$date) -or $date.Year -lt 1900) {
                    throw 'Enter a pay-period start as YYYY-MM-DD, in 1900 or later.'
                }
                $next.PayPeriodAnchor = $date
            }
            Rate {
                $next.Rate = Read-Number $text 'your hourly rate'
                $next.RateConfigured = $true
                if ($shift) {
                    $next.Shifts = $state.Shifts.Clone()
                    $updatedShift = $shift.Clone()
                    $updatedShift.Rate = $next.Rate
                    $next.Shifts[$today] = $updatedShift
                }
            }
            ClockIn {
                [datetime]$clockTime = [datetime]::MinValue
                if (-not [datetime]::TryParseExact($text, $timeFormats, $culture, 'AllowInnerWhite', [ref]$clockTime)) {
                    throw 'Enter a valid clock-in time, such as 8:50 AM.'
                }
                $start = $now.Date.Add($clockTime.TimeOfDay)
                if ($shift -and $shift.End -and $start -gt $shift.End) {
                    throw 'Clock-in must be before the saved stop time.'
                }
                $updatedShift = @{ End = $null }
                if ($shift) { $updatedShift = $shift.Clone() }
                $updatedShift.Start = $start
                $updatedShift.Rate = $state.Rate
                $next.Shifts = $state.Shifts.Clone()
                $next.Shifts[$today] = $updatedShift
            }
            CarryValue {
                $anchor = if ($state.PayPeriodAnchor) { $state.PayPeriodAnchor } else { $PayPeriodAnchor }
                $period = (Get-PeriodStart $now $anchor).ToString('yyyy-MM-dd')
                $hours = Read-PriorHours $text
                $next.Carry = $state.Carry.Clone()
                $next.Carry[$period] = @{ Value = $hours; Unit = 0 }
            }
        }
        Save-State $next
        $script:state = $next
        $button = $ui["Edit$editingField"]
        Close-Editor
        Update-Earnings $now
        Sync-Settings $now
        $ui.Status.Text = 'Saved.'
        $button.Focus() | Out-Null
    } catch {
        $ui.Status.Text = $_.Exception.Message
    }
})
$changeStop = {
    param($sender, $eventArgs)
    try {
        $now = [datetime]::Now
        $shift = $state.Shifts[$now.ToString('yyyy-MM-dd')]
        if ($shift -and $shift.Start -le $now -and (-not $shift.End -or $shift.End -le $now)) {
            $next = $state.Clone()
            $next.Shifts = $state.Shifts.Clone()
            $updatedShift = $shift.Clone()
            $message = 'Stopped for today.'
            if ($shift.End -and $sender -eq $ui.UndoStop) {
                $updatedShift.End = $null
                $message = 'Stop undone.'
            } elseif ($shift.End) {
                $updatedShift.Pauses = @(foreach ($pause in $shift.Pauses) { $pause }) + @(@{
                    Start = $shift.End
                    End = $now
                })
                $updatedShift.End = $null
                $message = 'Resumed.'
            } else {
                $updatedShift.End = $now
            }
            $next.Shifts[$now.ToString('yyyy-MM-dd')] = $updatedShift
            Save-State $next
            $script:state = $next
            Update-Earnings $now
            $ui.Status.Text = $message
        }
    } catch {
        $ui.Status.Text = $_.Exception.Message
    }
}
$ui.Stop.Add_Click($changeStop)
$ui.UndoStop.Add_Click($changeStop)
$ui.Mode.Add_Click({
    try {
        $next = $state.Clone()
        $next.Compact = -not $state.Compact
        Save-State $next
        $script:state = $next
        Set-Compact $state.Compact
    } catch {
        $ui.Status.Text = $_.Exception.Message
    }
})
$ui.TitleText.Add_MouseLeftButtonDown({ if ($state.Compact) { $window.DragMove() } })

$timer = [Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [timespan]::FromSeconds(1)
$timer.Add_Tick({ Update-Earnings })
$window.Add_Closed({ $timer.Stop() })
Set-Compact $state.Compact
Update-Earnings
$timer.Start()
$window.ShowDialog() | Out-Null















