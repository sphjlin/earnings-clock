param(
    [datetime]$PayPeriodAnchor = [datetime]::new(2026, 11, 8),
    [switch]$SmokeTest
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, System.Windows.Forms

$culture = [Globalization.CultureInfo]::GetCultureInfo('en-US')
$dataPath = Join-Path $env:LOCALAPPDATA 'EarningsClock\settings.xml'
$mutex = [Threading.Mutex]::new($false, 'Local\EarningsClock.Settings')
$ownsMutex = $false

#region Calculations and local data
function Get-DayKey([datetime]$Date) {
    $Date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-PeriodStart([datetime]$Date, [datetime]$Anchor) {
    $offset = ($Date.Date - $Anchor.Date).Days % 14
    $Date.Date.AddDays(-(($offset + 14) % 14))
}

function Get-WeekStart([datetime]$Date, [DayOfWeek]$StartDay) {
    $Date.Date.AddDays(-(([int]$Date.DayOfWeek - [int]$StartDay + 7) % 7))
}

function Get-ShiftHours($Shift, [datetime]$Now) {
    if ($null -ne $Shift.Hours) { return [decimal]$Shift.Hours }
    $end = $Now
    if ($Shift.End) { $end = $Shift.End }
    elseif ($Shift.PausedAt) { $end = $Shift.PausedAt }
    if ($end -gt $Now) { $end = $Now }
    if ($end -gt $Shift.Start.Date.AddDays(1)) { $end = $Shift.Start.Date.AddDays(1) }
    if ($end -le $Shift.Start) { return [decimal]0 }

    $ticks = $end.ToUniversalTime().Ticks - $Shift.Start.ToUniversalTime().Ticks
    $coveredUntil = $Shift.Start
    foreach ($pause in ($Shift.Pauses | Where-Object { $_ } | Sort-Object { $_.Start })) {
        $pauseStart = $pause.Start
        if ($pauseStart -lt $coveredUntil) { $pauseStart = $coveredUntil }
        $pauseEnd = $pause.End
        if ($pauseEnd -gt $end) { $pauseEnd = $end }
        if ($pauseEnd -gt $pauseStart) {
            $ticks -= $pauseEnd.ToUniversalTime().Ticks - $pauseStart.ToUniversalTime().Ticks
            $coveredUntil = $pauseEnd
        }
    }
    [math]::Max([decimal]0, ([decimal]$ticks / [timespan]::TicksPerHour) - ([decimal]$Shift.BreakMinutes / 60))
}

function Get-ScopeTotals($State, [string]$Scope, [datetime]$Start, [datetime]$Now) {
    $startKey = Get-DayKey $Start
    $today = Get-DayKey $Now
    $baseline = $State.Baselines["$Scope/$startKey"]
    $cutoff = ''
    if ($baseline -and $baseline.Cutoff -lt $today) { $cutoff = $baseline.Cutoff }
    $result = @{
        Hours = [decimal]0; Gross = [decimal]0; Prior = [decimal]0
        Incomplete = $false; Conflict = $false
        NeedsUpdate = ($cutoff -and $cutoff -lt (Get-DayKey $Now.AddDays(-1)))
    }
    $coveredHours = [decimal]0
    $coveredGross = [decimal]0

    foreach ($key in $State.Shifts.Keys) {
        if ($key -lt $startKey -or $key -gt $today) { continue }
        $shift = $State.Shifts[$key]
        if ($key -ne $today -and -not $shift.End -and $null -eq $shift.Hours) {
            if ($key -gt $cutoff) { $result.Incomplete = $true }
            continue
        }
        $hours = Get-ShiftHours $shift $Now
        $gross = $hours * [decimal]$shift.Rate
        if ($key -le $cutoff) {
            $coveredHours += $hours
            $coveredGross += $gross
            continue
        }
        $result.Hours += $hours
        $result.Gross += $gross
        if ($key -ne $today) { $result.Prior += $hours }
    }

    if ($cutoff) {
        $result.Hours += $baseline.Hours
        $result.Prior += $baseline.Hours
        if ([math]::Round($coveredHours - $baseline.Hours, 10) -gt 0) {
            $result.Conflict = -not $baseline.ConfirmedReplacement
            $result.Gross += $baseline.Hours * $baseline.Rate
        } else {
            $result.Gross += $coveredGross + ([math]::Max([decimal]0, $baseline.Hours - $coveredHours) * $baseline.Rate)
        }
    }
    if ($Scope -eq 'period' -and $State.Carry -and $Start.Date -lt $Now.Date) {
        foreach ($key in $State.Carry.Keys) {
            if ($key -eq $startKey -and -not $cutoff) {
                $result.Incomplete = $true
                break
            }
            if ($key -notlike "$startKey/*") { continue }
            $entryDay = $key.Substring(11)
            if ($entryDay -le $startKey -or $entryDay -gt $today -or $entryDay -le $cutoff) { continue }
            $legacyCutoff = [datetime]::ParseExact($entryDay, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture).AddDays(-1)
            if ((Get-DayKey $legacyCutoff) -gt $cutoff) {
                $result.Incomplete = $true
                break
            }
        }
    }
    $result
}

function Get-Snapshot($State, [datetime]$Now) {
    $weekStart = Get-WeekStart $Now $State.WeekStart
    $periodStart = Get-PeriodStart $Now $State.PayPeriodAnchor
    $week = Get-ScopeTotals $State 'week' $weekStart $Now
    $period = Get-ScopeTotals $State 'period' $periodStart $Now
    $shift = $State.Shifts[(Get-DayKey $Now)]
    $todayHours = if ($shift) { Get-ShiftHours $shift $Now } else { [decimal]0 }
    $todayGross = $todayHours * [decimal]$shift.Rate
    $factor = 1 - ([decimal]$State.Deduction / 100)
    $difference = [math]::Round($week.Hours - $State.WeeklyTarget, 10)
    @{
        Shift = $shift; TodayHours = $todayHours; TodayGross = $todayGross
        WeekStart = $weekStart; PeriodStart = $periodStart; Week = $week; Period = $period
        Remaining = [math]::Max([decimal]0, -$difference)
        Additional = [math]::Max([decimal]0, $difference)
        Progress = [math]::Min([decimal]1, $week.Hours / [decimal]$State.WeeklyTarget)
        Status = if ($difference -lt 0) { 'Working' } elseif ($difference -eq 0) { 'Reached' } else { 'Additional' }
        Net = $period.Gross * $factor
        Deductions = $period.Gross * (1 - $factor)
        Projection = [math]::Max([decimal]$period.Gross, ([decimal]$State.ExpectedHours * $State.Rate)) * $factor
    }
}

function Initialize-EarningsState($Existing, [datetime]$Anchor) {
    $defaults = @{
        SchemaVersion = 2; Rate = [decimal]0; Shifts = @{}; Carry = @{}
        Baselines = @{}; Celebrated = @{}; Mode = 'Nano'; Topmost = $true
        Confetti = $true; WeeklyTarget = [decimal]40; WeekStart = 'Monday'
        Deduction = [decimal]20; ExpectedHours = [decimal]80; PayPeriodAnchor = $Anchor.Date
    }
    if ($null -eq $Existing) { return $defaults }
    if ($Existing -isnot [hashtable] -or ($Existing.SchemaVersion -and $Existing.SchemaVersion -ne 2) -or
        $Existing.Shifts -isnot [hashtable] -or $Existing.Carry -isnot [hashtable]) {
        throw 'The saved data format is unsupported.'
    }
    if (-not $Existing.SchemaVersion -and $Existing.Compact) { $defaults.Mode = 'Compact' }
    elseif (-not $Existing.SchemaVersion -and $Existing.ContainsKey('Compact')) {
        $defaults.Mode = 'Compact'
        $defaults.Topmost = $false
    }
    if ($Existing.Anchor -and -not $Existing.PayPeriodAnchor) { $defaults.PayPeriodAnchor = [datetime]$Existing.Anchor }
    foreach ($key in $Existing.Keys) { $defaults[$key] = $Existing[$key] }
    if ($defaults.Mode -eq 'Expanded') { $defaults.Mode = 'Compact' }
    $defaults.SchemaVersion = 2
    if ($defaults.WeeklyTarget -le 0 -or $defaults.Deduction -lt 0 -or $defaults.Deduction -gt 100 -or
        $defaults.Mode -notin 'Nano','Compact' -or $defaults.Baselines -isnot [hashtable] -or
        $defaults.Celebrated -isnot [hashtable] -or $defaults.Rate -lt 0 -or $defaults.ExpectedHours -lt 0 -or
        $defaults.WeekStart -notin [enum]::GetNames([DayOfWeek])) {
        throw 'Saved preferences contain invalid values.'
    }
    foreach ($key in $defaults.Carry.Keys) {
        $value = $defaults.Carry[$key]
        if ($key -match '^\d{4}-\d{2}-\d{2}$' -and $value -is [hashtable] -and
            $value.ContainsKey('Unit') -and $value.ContainsKey('Value') -and [decimal]$value.Value -ge 0) { continue }
        if ($key -notmatch '^\d{4}-\d{2}-\d{2}/\d{4}-\d{2}-\d{2}$' -or
            [decimal]$value -lt 0) { throw 'A saved cumulative total is invalid.' }
    }
    $defaults
}

function Save-EarningsState([string]$Path, $State) {
    if (-not ('EarningsClockFiles' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class EarningsClockFiles
{
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool MoveFileEx(string source, string destination, int flags);

    public static void Replace(string source, string destination)
    {
        const int ReplaceExisting = 1;
        const int WriteThrough = 8;
        if (!MoveFileEx(source, destination, ReplaceExisting | WriteThrough))
            throw new Win32Exception(Marshal.GetLastWin32Error());
    }
}
'@
    }
    $directory = Split-Path -Parent $Path
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    $temporaryPath = Join-Path $directory ([guid]::NewGuid().ToString() + '.tmp')
    try {
        Export-Clixml -InputObject $State -LiteralPath $temporaryPath -Depth 12
        [EarningsClockFiles]::Replace($temporaryPath, $Path)
    } finally {
        if ([IO.File]::Exists($temporaryPath)) { [IO.File]::Delete($temporaryPath) }
    }
}
#endregion

#region Embedded WPF layouts and visual resources
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Earnings Clock" WindowStyle="None" ResizeMode="NoResize"
        AllowsTransparency="True" Background="Transparent" ShowActivated="False"
        FontFamily="Segoe UI Variable, Segoe UI" UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display" Width="254" Height="164">
    <Window.Resources>
        <SolidColorBrush x:Key="Ink" Color="#E1EFE4"/>
        <SolidColorBrush x:Key="Secondary" Color="#B1C7B9"/>
        <SolidColorBrush x:Key="Rim" Color="#82998D"/>
        <SolidColorBrush x:Key="Divider" Color="#6A7B73"/>
        <SolidColorBrush x:Key="Track" Color="#5C6E67"/>
        <SolidColorBrush x:Key="Elevated" Color="#40554D"/>
        <SolidColorBrush x:Key="Hover" Color="#526A60"/>
        <SolidColorBrush x:Key="Error" Color="#FFD0CC"/>
        <SolidColorBrush x:Key="WorkingAccent" Color="#A4D2B4"/>
        <SolidColorBrush x:Key="ReachedAccent" Color="#B6E9A7"/>
        <SolidColorBrush x:Key="AdditionalAccent" Color="#F1D6A9"/>
        <LinearGradientBrush x:Key="WorkingSurface" StartPoint="0,0" EndPoint="0.9,1">
            <GradientStop Color="#354943"/>
            <GradientStop Color="#293C39" Offset="1"/>
        </LinearGradientBrush>
        <LinearGradientBrush x:Key="ReachedSurface" StartPoint="0,0" EndPoint="0.9,1">
            <GradientStop Color="#365D4E"/>
            <GradientStop Color="#29483D" Offset="1"/>
        </LinearGradientBrush>
        <LinearGradientBrush x:Key="AdditionalSurface" StartPoint="0,0" EndPoint="0.9,1">
            <GradientStop Color="#524C3F"/>
            <GradientStop Color="#3F3B31" Offset="1"/>
        </LinearGradientBrush>
        <Style TargetType="TextBlock">
            <Setter Property="Foreground" Value="{StaticResource Ink}"/>
            <Setter Property="Typography.NumeralAlignment" Value="Tabular"/>
            <Setter Property="FontSize" Value="12"/>
        </Style>
        <Style x:Key="QuietButton" TargetType="Button">
            <Setter Property="Foreground" Value="{StaticResource Ink}"/>
            <Setter Property="Background" Value="{StaticResource Elevated}"/>
            <Setter Property="Padding" Value="8,4"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="ButtonSurface" Background="{TemplateBinding Background}"
                                Padding="{TemplateBinding Padding}" CornerRadius="6"
                                BorderBrush="Transparent" BorderThickness="1">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"
                                              RecognizesAccessKey="True"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="ButtonSurface" Property="Background" Value="{StaticResource Hover}"/>
                            </Trigger>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="ButtonSurface" Property="BorderBrush" Value="{StaticResource Ink}"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="ButtonSurface" Property="Opacity" Value="0.5"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="ProgressBar">
            <Setter Property="Foreground" Value="{StaticResource WorkingAccent}"/>
            <Setter Property="Background" Value="{StaticResource Track}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ProgressBar">
                        <Border Background="{TemplateBinding Background}" CornerRadius="3">
                            <Grid x:Name="PART_Track">
                                <Border x:Name="PART_Indicator" HorizontalAlignment="Left"
                                        Background="{TemplateBinding Foreground}" CornerRadius="3"/>
                            </Grid>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>
    <Border x:Name="Shell" BorderBrush="{StaticResource Rim}" BorderThickness="1"
            CornerRadius="16" Background="{StaticResource WorkingSurface}">
        <Border BorderBrush="#24FFFFFF" BorderThickness="1,1,1,0" CornerRadius="15">
            <Grid x:Name="Root" Background="Transparent">
                <ContentControl x:Name="Widget" IsTabStop="False" HorizontalContentAlignment="Stretch"
                                VerticalContentAlignment="Stretch"/>
                <Canvas x:Name="Particles" IsHitTestVisible="False" ClipToBounds="True"/>
            </Grid>
        </Border>
    </Border>
</Window>
'@

$editorXaml = @'
<DockPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
           xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
           Margin="14,10,14,12">
    <DockPanel.Resources>
        <Style x:Key="FieldLabel" TargetType="TextBlock">
            <Setter Property="Margin" Value="0,6,0,2"/>
            <Setter Property="TextWrapping" Value="Wrap"/>
        </Style>
        <Style TargetType="TextBox">
            <Setter Property="MinHeight" Value="25"/>
            <Setter Property="Padding" Value="5,2"/>
            <Setter Property="Background" Value="{DynamicResource Elevated}"/>
            <Setter Property="Foreground" Value="{DynamicResource Ink}"/>
            <Setter Property="BorderBrush" Value="{DynamicResource Rim}"/>
            <Setter Property="CaretBrush" Value="{DynamicResource Ink}"/>
        </Style>
    </DockPanel.Resources>
    <StackPanel DockPanel.Dock="Bottom">
        <TextBlock x:Name="ErrorText" Foreground="{DynamicResource Error}" TextWrapping="Wrap"
                   AutomationProperties.LiveSetting="Polite"/>
        <StackPanel Orientation="Horizontal" Margin="0,8,0,0">
            <Button x:Name="SaveButton" Style="{DynamicResource QuietButton}" Content="_Save" IsDefault="True"/>
            <Button Style="{DynamicResource QuietButton}" Content="_Cancel" IsCancel="True" Margin="8,0,0,0"/>
        </StackPanel>
    </StackPanel>
    <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
        <StackPanel Margin="0,0,6,0">
            <TextBlock x:Name="HoursHint" Foreground="{DynamicResource Secondary}" TextWrapping="Wrap"
                       Text="Enter hours before today as H:MM (for example, 23:30). Today is counted separately."/>
            <TextBlock Style="{StaticResource FieldLabel}" Text="Today’s clock-in"/>
            <TextBox x:Name="Clock" AutomationProperties.Name="Today’s clock-in" ToolTip="For example, 8:50 AM or 08:50"/>
            <TextBlock Style="{StaticResource FieldLabel}" Text="Hours worked this week before today"/>
            <TextBox x:Name="WeekHours" AutomationProperties.Name="Hours worked this week before today"/>
            <TextBlock x:Name="WeekHint" Foreground="{DynamicResource Secondary}" TextWrapping="Wrap"/>
            <TextBlock Style="{StaticResource FieldLabel}" Text="Hours worked this pay period before today"/>
            <TextBox x:Name="PeriodHours" AutomationProperties.Name="Hours worked this pay period before today"/>
            <TextBlock x:Name="PeriodHint" Foreground="{DynamicResource Secondary}" TextWrapping="Wrap"/>
            <TextBlock Style="{StaticResource FieldLabel}" Text="Unpaid break today (minutes)"/>
            <TextBox x:Name="BreakMinutes" AutomationProperties.Name="Unpaid break today in minutes"/>
            <Expander x:Name="Advanced" Header="_Advanced" Margin="0,9,0,1" Foreground="{DynamicResource Ink}">
                <StackPanel Margin="8,0,0,0">
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition/>
                            <ColumnDefinition Width="10"/>
                            <ColumnDefinition/>
                        </Grid.ColumnDefinitions>
                        <StackPanel>
                            <TextBlock Style="{StaticResource FieldLabel}" Text="Hourly rate ($)"/>
                            <TextBox x:Name="Rate" AutomationProperties.Name="Hourly rate in dollars"/>
                        </StackPanel>
                        <StackPanel Grid.Column="2">
                            <TextBlock Style="{StaticResource FieldLabel}" Text="Estimated deductions (%)"/>
                            <TextBox x:Name="Deduction" AutomationProperties.Name="Estimated deductions percentage"/>
                        </StackPanel>
                    </Grid>
                    <TextBlock Style="{StaticResource FieldLabel}" Text="Weekly goal (hours)"/>
                    <TextBox x:Name="Target" AutomationProperties.Name="Weekly goal in hours"/>
                    <TextBlock Style="{StaticResource FieldLabel}" Text="Workweek starts on"/>
                    <ComboBox x:Name="WeekStart" MinHeight="25" AutomationProperties.Name="Workweek starts on"/>
                    <TextBlock Style="{StaticResource FieldLabel}" Text="First day of a pay period (YYYY-MM-DD)"/>
                    <TextBox x:Name="Anchor" AutomationProperties.Name="First day of a pay period"/>
                    <CheckBox x:Name="Topmost" Content="Always on top" Foreground="{DynamicResource Ink}" Margin="0,8,0,0"/>
                    <CheckBox x:Name="Confetti" Content="Celebrate weekly goal" Foreground="{DynamicResource Ink}" Margin="0,6,0,0"/>
                </StackPanel>
            </Expander>
        </StackPanel>
    </ScrollViewer>
</DockPanel>
'@
#endregion

#region Hours editor and settings
function Read-EditNumber([string]$Text, [decimal]$Minimum, [decimal]$Maximum) {
    $number = [decimal]0
    if (-not [decimal]::TryParse($Text.Trim(), 'Number', $culture, [ref]$number) -or
        $number -lt $Minimum -or $number -gt $Maximum) { throw "Enter a number from $Minimum to $Maximum." }
    $number
}

function Read-EditHours([string]$Text, [decimal]$Maximum) {
    if ($Text.Trim() -match '^(\d{1,3}):([0-5]\d)$') {
        $hours = [decimal]$Matches[1] + [decimal]$Matches[2] / 60
        if ($hours -le $Maximum) { return $hours }
    } elseif ($Text.Trim() -match '^\d{1,3}$' -and [decimal]$Text -le $Maximum) {
        return [decimal]$Text
    }
    throw "Enter up to $Maximum hours as H:MM."
}

function Format-EditHours([decimal]$Hours) {
    $minutes = [math]::Round($Hours * 60)
    '{0}:{1:00}' -f [math]::Floor($minutes / 60), ($minutes % 60)
}

function Save-EnteredHours($Next, [string]$Scope, [datetime]$Start, [datetime]$Day, [string]$Text, [decimal]$Rate) {
    $hours = Read-EditHours $Text (24 * ($Day.Date - $Start.Date).Days)
    if ($Start.Date -eq $Day.Date) { return }
    $Next.Baselines["$Scope/$(Get-DayKey $Start)"] = @{
        Hours = $hours; Cutoff = Get-DayKey $Day.AddDays(-1)
        Rate = $Rate; ConfirmedReplacement = $true
    }
}

function Show-Editor([string]$Kind) {
    $opened = [datetime]::Now
    $day = Get-DayKey $opened
    $snapshot = Get-Snapshot $state $opened
    $shift = $snapshot.Shift
    $dialog = [Windows.Window]::new()
    $dialog.Owner = $window
    $dialog.WindowStartupLocation = 'CenterOwner'
    $dialog.Title = if ($Kind -eq 'Settings') { 'Earnings Clock settings' } else { 'Edit hours' }
    $dialog.Width = 332
    $dialog.Height = if ($Kind -eq 'Settings') { 565 } else { 382 }
    $dialog.ResizeMode = 'NoResize'
    $dialog.Background = $window.Resources['WorkingSurface']
    $dialog.Foreground = $window.Resources['Ink']
    $dialog.FontFamily = $window.FontFamily
    $dialog.Resources.MergedDictionaries.Add($window.Resources)
    $area = [Windows.Forms.Screen]::FromHandle(([Windows.Interop.WindowInteropHelper]::new($window)).Handle).WorkingArea
    $scale = [Windows.PresentationSource]::FromVisual($window).CompositionTarget.TransformFromDevice
    $dialog.Height = [math]::Min($dialog.Height, $area.Height * $scale.M22 - 20)

    $reader = [System.Xml.XmlNodeReader]::new([xml]$editorXaml)
    try { $dialog.Content = [Windows.Markup.XamlReader]::Load($reader) }
    finally { $reader.Dispose() }
    $fields = @{}
    foreach ($key in 'Clock','WeekHours','WeekHint','PeriodHours','PeriodHint','Rate','Deduction','BreakMinutes',
                      'Advanced','Target','WeekStart','Anchor','Topmost','Confetti','ErrorText','SaveButton') {
        $fields[$key] = $dialog.Content.FindName($key)
    }
    $fields.Clock.Text = if ($shift.Start) { $shift.Start.ToString('h:mm tt', $culture) } else { '' }
    $initialClock = $fields.Clock.Text
    $fields.Rate.Text = $state.Rate.ToString($culture)
    $fields.Deduction.Text = $state.Deduction.ToString($culture)
    $fields.BreakMinutes.Text = ([decimal]$shift.BreakMinutes).ToString($culture)
    $fields.Target.Text = $state.WeeklyTarget.ToString($culture)
    $fields.WeekStart.ItemsSource = [enum]::GetNames([DayOfWeek])
    $fields.WeekStart.SelectedItem = $state.WeekStart
    $fields.Anchor.Text = Get-DayKey $state.PayPeriodAnchor
    $fields.Topmost.IsChecked = $state.Topmost
    $fields.Confetti.IsChecked = $state.Confetti
    $fields.Advanced.IsExpanded = $Kind -eq 'Settings'

    $initialHours = @{}
    foreach ($scope in 'Week','Period') {
        $start = $snapshot["${scope}Start"]
        $totals = $snapshot[$scope]
        $field = $fields["${scope}Hours"]
        $hint = $fields["${scope}Hint"]
        if ($start -eq $opened.Date) {
            $field.IsEnabled = $false
            $hint.Text = 'Starts today.'
        } elseif ($totals.Incomplete -or $totals.Conflict -or $totals.NeedsUpdate) {
            $hint.Text = "Recorded so far: $(Format-EditHours $totals.Prior). Enter the total from your timesheet."
        } else {
            $field.Text = Format-EditHours $totals.Prior
            $hint.Visibility = 'Collapsed'
        }
        $initialHours[$scope] = $field.Text
    }

    $result = @{}
    $fields.SaveButton.Add_Click({
        $fields.ErrorText.Text = ''
        $errorField = $null
        try {
            $now = [datetime]::Now
            if ((Get-DayKey $now) -ne $day) { throw 'A new day has started. Reopen Edit hours.' }
            $next = $state.Clone()
            $next.Shifts = $state.Shifts.Clone()
            $next.Baselines = $state.Baselines.Clone()

            $errorField = $fields.Rate
            $next.Rate = Read-EditNumber $fields.Rate.Text 0 1000000000
            $errorField = $fields.Deduction
            $next.Deduction = Read-EditNumber $fields.Deduction.Text 0 100
            $errorField = $fields.BreakMinutes
            $breakMinutes = Read-EditNumber $fields.BreakMinutes.Text 0 1440
            $errorField = $fields.Target
            $next.WeeklyTarget = Read-EditNumber $fields.Target.Text 0.01 168
            $next.WeekStart = [string]$fields.WeekStart.SelectedItem
            $next.Topmost = [bool]$fields.Topmost.IsChecked
            $next.Confetti = [bool]$fields.Confetti.IsChecked
            $errorField = $fields.Anchor
            $date = [datetime]::MinValue
            if (-not [datetime]::TryParseExact($fields.Anchor.Text.Trim(), 'yyyy-MM-dd', $culture, 'None', [ref]$date) -or
                $date.Year -lt 1900 -or $date.Year -gt 9998) { throw 'Enter a pay-period start date as YYYY-MM-DD.' }
            $next.PayPeriodAnchor = $date

            $errorField = $fields.Clock
            $clock = $fields.Clock.Text.Trim()
            $record = if ($shift) { $shift.Clone() } else { @{ Rate = $next.Rate } }
            if ($clock -ne $initialClock) {
                if (-not $clock) { throw 'Keep the saved clock-in or enter the corrected time.' }
                $time = [datetime]::MinValue
                $formats = [string[]]@('h:mm tt','h:mm:ss tt','H:mm','H:mm:ss')
                if (-not [datetime]::TryParseExact($clock, $formats, $culture, 'AllowInnerWhite', [ref]$time)) {
                    throw 'Enter a clock-in time such as 8:50 AM or 08:50.'
                }
                $record.Start = $opened.Date.Add($time.TimeOfDay)
                if (($record.End -and $record.Start -gt $record.End) -or
                    ($record.PausedAt -and $record.Start -gt $record.PausedAt)) {
                    throw 'Clock-in must be at or before the saved stop or pause.'
                }
            }
            if ($shift -or $clock) {
                if (-not $record.End -and $null -eq $record.Hours) { $record.Rate = $next.Rate }
                $record.BreakMinutes = $breakMinutes
                $next.Shifts[$day] = $record
            }

            $changed = @{}
            foreach ($scope in 'Week','Period') {
                $errorField = $fields["${scope}Hours"]
                $hours = $errorField.Text.Trim()
                if (-not $errorField.IsEnabled -or -not $hours -or $hours -eq $initialHours[$scope]) { continue }
                $scheduleChanged = if ($scope -eq 'Week') { $next.WeekStart -ne $state.WeekStart }
                                   else { $next.PayPeriodAnchor -ne $state.PayPeriodAnchor }
                if ($scheduleChanged) { throw 'Save the new schedule first, then reopen Edit hours to enter totals for it.' }
                $start = $snapshot["${scope}Start"]
                $key = "$($scope.ToLowerInvariant())/$(Get-DayKey $start)"
                $existing = $state.Baselines[$key]
                $baselineRate = if ($existing -and $existing.Cutoff -eq (Get-DayKey $opened.AddDays(-1))) { $existing.Rate }
                                else { $next.Rate }
                Save-EnteredHours $next ($scope.ToLowerInvariant()) $start $opened $hours $baselineRate
                $changed[$scope] = $true
            }

            if ($changed.Count) {
                $weekKey = Get-DayKey $snapshot.WeekStart
                $periodKey = Get-DayKey $snapshot.PeriodStart
                $week = $next.Baselines["week/$weekKey"]
                $period = $next.Baselines["period/$periodKey"]
                if ($week -and $period -and $week.Cutoff -eq $period.Cutoff -and
                    (($weekKey -ge $periodKey -and $week.Hours -gt $period.Hours) -or
                     ($periodKey -ge $weekKey -and $period.Hours -gt $week.Hours))) {
                    $errorField = if ($changed.Week) { $fields.WeekHours } else { $fields.PeriodHours }
                    throw 'Check both totals. The date range covering more days cannot have fewer hours.'
                }
            }

            $errorField = $null
            Commit-State $next
            $dialog.DialogResult = $true
        } catch {
            $fields.ErrorText.Text = $_.Exception.Message
            if ($errorField) {
                $errorField.BringIntoView()
                $errorField.Focus() | Out-Null
            }
        }
    })

    if ($SmokeTest) {
        $verifyEditor = {
            try {
                if ($Kind -eq 'Settings') {
                    $fields.Deduction.Text = '101'
                    $fields.SaveButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    if (-not $fields.ErrorText.Text -or $state.Deduction -ne 20) { throw 'Deduction validation did not preserve settings.' }
                    $fields.Deduction.Text = '25'
                    $fields.Rate.Text = '23'
                } else {
                    if ($fields.Rate.IsVisible -or $fields.Deduction.IsVisible -or -not $fields.BreakMinutes.IsVisible) {
                        throw 'Edit hours did not keep only the everyday fields visible.'
                    }
                    $fields.Clock.Text = '08:00'
                    if ($fields.PeriodHours.IsEnabled) { $fields.PeriodHours.Text = '2:30' }
                }
                $fields.SaveButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                if ($dialog.DialogResult -ne $true) { throw "Editor did not save. $($fields.ErrorText.Text)" }
            } catch {
                $result.Error = $_
                $dialog.Close()
            }
        }
        $null = $dialog.Dispatcher.BeginInvoke([Action]$verifyEditor, [Windows.Threading.DispatcherPriority]::ApplicationIdle)
    }
    if ($dialog.ShowDialog()) {
        $window.Topmost = $state.Topmost
        $ui.Pin.IsChecked = $state.Topmost
        Update-Widget
    }
    if ($result.Error) { throw $result.Error }
}
#endregion

#region Widget rendering, milestones, and shift actions
function Show-Notice([string]$Text) {
    [Windows.MessageBox]::Show($Text, 'Earnings Clock') | Out-Null
}

function Commit-State($Next) {
    if (-not $SmokeTest) { Save-EarningsState $dataPath $Next }
    $script:state = $Next
}

function Money([decimal]$Amount) { $Amount.ToString('C2', $culture) }

function Duration([decimal]$Hours, [switch]$RoundUp) {
    $minutes = if ($RoundUp) { [math]::Ceiling([math]::Round($Hours * 60, 8)) }
               else { [math]::Floor([math]::Round($Hours * 60, 8)) }
    if ($Hours -gt 0 -and $minutes -eq 0) { return '<1m' }
    if ($minutes -lt 60) { return "${minutes}m" }
    '{0}h {1:00}m' -f [math]::Floor($minutes / 60), ($minutes % 60)
}

function Set-Text($Control, [string]$Value) {
    if ($Control -and $Control.Text -cne $Value) { $Control.Text = $Value }
}

function New-Text([string]$Text, [int]$Size = 12, [switch]$Muted, [switch]$Strong) {
    $block = [Windows.Controls.TextBlock]::new()
    $block.Text = $Text
    $block.FontSize = $Size
    if ($Muted) { $block.Foreground = $window.Resources['Secondary'] }
    else { $block.Foreground = $window.Resources['Ink'] }
    if ($Strong) { $block.FontWeight = 'SemiBold' }
    $block.Typography.NumeralAlignment = 'Tabular'
    $block
}

function Add-Metric($Panel, [string]$Key, [string]$Label, [int]$Size, [int]$Height) {
    $caption = New-Text $Label 11 -Muted
    $Panel.Children.Add($caption) | Out-Null
    $value = New-Text '' $Size -Strong
    $box = [Windows.Controls.Viewbox]::new()
    $box.Height = $Height
    $box.StretchDirection = 'DownOnly'
    $box.HorizontalAlignment = 'Left'
    $box.Child = $value
    $Panel.Children.Add($box) | Out-Null
    $script:ui[$Key] = $value
    $script:ui["${Key}Caption"] = $caption
}

function New-QuietButton([string]$Content, [string]$Name) {
    $button = [Windows.Controls.Button]::new()
    $button.Style = $window.Resources['QuietButton']
    $button.Content = $Content
    $button.ToolTip = $Name
    [Windows.Automation.AutomationProperties]::SetName($button, $Name)
    $button
}

function Add-MenuItem([string]$Label, [scriptblock]$Action, [string]$Tag) {
    $item = [Windows.Controls.MenuItem]::new()
    $item.Header = $Label
    $item.Tag = $Tag
    $item.Add_Click($Action)
    $menu.Items.Add($item) | Out-Null
    $item
}

function Set-Mode([string]$Mode) {
    $script:ui = @{}
    $window.Width = if ($Mode -eq 'Nano') { 370 } else { 254 }
    $window.Height = if ($Mode -eq 'Nano') { 58 } else { 162 }
    $window.Topmost = $state.Topmost

    $container = [Windows.Controls.Grid]::new()
    $container.Margin = if ($Mode -eq 'Nano') { [Windows.Thickness]::new(10,4,7,4) }
                        else { [Windows.Thickness]::new(12,8,10,8) }
    $body = [Windows.Controls.StackPanel]::new()
    $weekly = [Windows.Controls.StackPanel]::new()
    $net = [Windows.Controls.StackPanel]::new()
    $today = [Windows.Controls.StackPanel]::new()
    $menu = [Windows.Controls.ContextMenu]::new()
    $null = Add-MenuItem '_Edit hours…' { Show-Editor 'Hours' }
    $otherMode = if ($Mode -eq 'Nano') { 'Compact' } else { 'Nano' }
    $null = Add-MenuItem "Switch to _$otherMode" {
        param($sender, $eventArgs)
        try {
            $next = $state.Clone()
            $next.Mode = $sender.Tag
            Commit-State $next
            Set-Mode $state.Mode
            Update-Widget
        } catch { Show-Notice $_.Exception.Message }
    } $otherMode
    $pin = Add-MenuItem 'Always on _top' {
        param($sender, $eventArgs)
        try {
            $next = $state.Clone()
            $next.Topmost = -not $state.Topmost
            Commit-State $next
            $window.Topmost = $state.Topmost
        } catch {
            $sender.IsChecked = $state.Topmost
            Show-Notice $_.Exception.Message
        }
    }
    $pin.IsCheckable = $true
    $pin.IsChecked = $state.Topmost
    $ui.Pin = $pin
    $null = Add-MenuItem '_Settings…' { Show-Editor 'Settings' }
    $ui.Pause = Add-MenuItem '_Pause' { Invoke-ShiftAction 'Pause' }
    $ui.End = Add-MenuItem 'End _shift' {
        $shift = $state.Shifts[(Get-DayKey ([datetime]::Now))]
        if ($shift.End) { Invoke-ShiftAction 'Undo' }
        else { Invoke-ShiftAction 'End' }
    }
    $menu.Items.Add([Windows.Controls.Separator]::new()) | Out-Null
    $null = Add-MenuItem '_Close' { $window.Close() }

    $overflow = New-QuietButton '⋯' 'Open Earnings Clock menu'
    $ui.Overflow = $overflow
    $overflow.FontSize = 16
    $overflow.Width = 28
    $overflow.Height = 25
    $overflow.Padding = [Windows.Thickness]::new(0)
    $overflow.Background = [Windows.Media.Brushes]::Transparent
    $overflow.HorizontalAlignment = 'Right'
    $overflow.VerticalAlignment = 'Top'
    $overflow.ContextMenu = $menu
    $overflow.Add_Click({
        param($sender, $eventArgs)
        $sender.ContextMenu.PlacementTarget = $sender
        $sender.ContextMenu.Placement = 'Bottom'
        $sender.ContextMenu.IsOpen = $true
    })
    $container.ContextMenu = $menu

    if ($Mode -eq 'Nano') {
        foreach ($width in 0.86,1.08,1.06) {
            $column = [Windows.Controls.ColumnDefinition]::new()
            $column.Width = [Windows.GridLength]::new($width, 'Star')
            $container.ColumnDefinitions.Add($column)
        }
        $menuColumn = [Windows.Controls.ColumnDefinition]::new()
        $menuColumn.Width = [Windows.GridLength]::new(30)
        $container.ColumnDefinitions.Add($menuColumn)
        $index = 0
        foreach ($panel in $today,$weekly,$net) {
            $panel.VerticalAlignment = 'Center'
            $panel.Margin = [Windows.Thickness]::new(0,0,8,0)
            [Windows.Controls.Grid]::SetColumn($panel, $index++)
            $container.Children.Add($panel) | Out-Null
        }
        [Windows.Controls.Grid]::SetColumn($overflow, 3)
        $overflow.VerticalAlignment = 'Center'
        $net.Margin = [Windows.Thickness]::new(0,0,5,0)
        Add-Metric $today 'Today' 'Today · Gross' 18 24
        Add-Metric $weekly 'Week' 'Week left' 15 21
        Add-Metric $net 'Net' 'Pay period · Est. net' 17 24
    } else {
        $body.Margin = [Windows.Thickness]::new(0,0,3,0)
        $body.Children.Add($today) | Out-Null
        $body.Children.Add($weekly) | Out-Null
        $body.Children.Add($net) | Out-Null
        $today.Margin = [Windows.Thickness]::new(0,0,30,0)
        $weekly.Margin = [Windows.Thickness]::new(0,7,0,0)
        $net.Margin = [Windows.Thickness]::new(0,7,0,0)
        Add-Metric $today 'Today' 'Today · Gross' 31 39
        Add-Metric $net 'Net' 'Pay period · Est. net' 23 30

        $line = [Windows.Controls.DockPanel]::new()
        $ui.Total = New-Text '' 11 -Muted
        $ui.Total.Margin = [Windows.Thickness]::new(6,0,0,0)
        [Windows.Controls.DockPanel]::SetDock($ui.Total, 'Right')
        $line.Children.Add($ui.Total) | Out-Null
        $ui.Week = New-Text '' 13 -Strong
        $line.Children.Add($ui.Week) | Out-Null
        $weekly.Children.Add($line) | Out-Null
        $container.Children.Add($body) | Out-Null
    }
    $ui.Progress = [Windows.Controls.ProgressBar]::new()
    $ui.Progress.Maximum = 1
    $ui.Progress.Height = if ($Mode -eq 'Nano') { 3 } else { 5 }
    $ui.Progress.Margin = [Windows.Thickness]::new(0,3,0,0)
    [Windows.Automation.AutomationProperties]::SetName($ui.Progress, 'Weekly hours progress')
    $weekly.Children.Add($ui.Progress) | Out-Null
    $container.Children.Add($overflow) | Out-Null
    $widget.Content = $container
    if ($window.IsLoaded) { Limit-Window }
}

function Invoke-Confetti {
    $particles.Children.Clear()
    $colors = @('WorkingAccent','Ink','AdditionalAccent','ReachedAccent')
    $count = if ($state.Mode -eq 'Nano') { 16 } else { 22 }
    $random = [Random]::new()
    for ($i = 0; $i -lt $count; $i++) {
        $piece = [Windows.Shapes.Rectangle]::new()
        $piece.Width = 2 + $random.NextDouble() * 2
        $piece.Height = 3 + $random.NextDouble() * 3
        $piece.RadiusX = 1
        $piece.RadiusY = 1
        $piece.Fill = $window.Resources[$colors[$i % $colors.Count]]
        $piece.RenderTransform = [Windows.Media.TranslateTransform]::new()
        [Windows.Controls.Canvas]::SetLeft($piece, ($random.NextDouble() * ($particles.ActualWidth - 12) + 6))
        [Windows.Controls.Canvas]::SetTop($piece, ($random.NextDouble() * ($particles.ActualHeight / 3) + 4))
        $particles.Children.Add($piece) | Out-Null
        $length = [Windows.Duration]::new([timespan]::FromMilliseconds(1200))
        $piece.RenderTransform.BeginAnimation([Windows.Media.TranslateTransform]::YProperty,
            [Windows.Media.Animation.DoubleAnimation]::new(-4, 15 + $random.NextDouble() * 17, $length))
        $piece.BeginAnimation([Windows.UIElement]::OpacityProperty,
            [Windows.Media.Animation.DoubleAnimation]::new(0.85, 0, $length))
    }
    $cleanup.Stop()
    $cleanup.Start()
}

function Update-Widget([datetime]$Now = [datetime]::Now) {
    $s = Get-Snapshot $state $Now
    $shift = $s.Shift
    $phase = if (-not $shift) { 'Clock-in needed' } elseif ($shift.End -or $null -ne $shift.Hours) { 'Confirmed / ended' }
             elseif ($shift.PausedAt) { 'Paused estimate' } elseif ($shift.Start -gt $Now) { 'Waiting for clock-in' }
             else { 'Live estimate' }
    Set-Text $ui.Today (Money $s.TodayGross)
    $todayTip = "$(Duration $s.TodayHours) worked · $phase"
    if ($ui.Today.ToolTip -ne $todayTip) { $ui.Today.ToolTip = $todayTip }
    Set-Text $ui.Net (Money $s.Net)
    $weekWarning = $s.Week.Conflict -or $s.Week.Incomplete -or $s.Week.NeedsUpdate
    $payWarning = $s.Period.Conflict -or $s.Period.Incomplete -or $s.Period.NeedsUpdate
    $weekMarker = if ($weekWarning) { ' *' } else { '' }
    $weekText = switch ($s.Status) {
        Working { "$(Duration $s.Remaining -RoundUp) left" }
        Reached { 'Weekly goal reached ✓' }
        Additional { "+$(Duration $s.Additional) additional" }
    }
    if ($state.Mode -eq 'Nano') {
        switch ($s.Status) {
            Working { Set-Text $ui.WeekCaption "Week left$weekMarker"; $weekText = Duration $s.Remaining -RoundUp }
            Reached { Set-Text $ui.WeekCaption "This week$weekMarker"; $weekText = 'Goal reached ✓' }
            Additional { Set-Text $ui.WeekCaption "Extra this week$weekMarker"; $weekText = "+$(Duration $s.Additional)" }
        }
    }
    Set-Text $ui.Week $weekText
    $weekTotal = '{0:0.##}/{1:0.##}h' -f $s.Week.Hours, $state.WeeklyTarget
    Set-Text $ui.Total "$weekTotal$weekMarker"
    $weekDates = '{0:MMM d} – {1:MMM d, yyyy}' -f $s.WeekStart, $s.WeekStart.AddDays(6)
    $periodDates = '{0:MMM d} – {1:MMM d, yyyy}' -f $s.PeriodStart, $s.PeriodStart.AddDays(13)
    $weekNote = if ($weekWarning) { 'Update earlier hours in Edit hours.' } else { 'Based on recorded hours.' }
    $periodNote = if ($payWarning) { 'Update earlier hours in Edit hours.' } else { 'Based on recorded hours.' }
    $netLabel = 'Pay period · Est. net'
    if ($payWarning) { $netLabel += ' *' }
    Set-Text $ui.NetCaption $netLabel
    $weekTip = "$weekDates · $weekTotal. $weekNote"
    if ($ui.Week.ToolTip -ne $weekTip) { $ui.Week.ToolTip = $weekTip }
    $netTip = "Current pay period · $periodDates · Accrued gross $(Money $s.Period.Gross). $periodNote"
    if ($ui.Net.ToolTip -ne $netTip) { $ui.Net.ToolTip = $netTip }
    if ($ui.Progress.Value -ne [double]$s.Progress) { $ui.Progress.Value = [double]$s.Progress }

    $canPause = $shift -and -not $shift.End -and $null -eq $shift.Hours -and $shift.Start -le $Now
    $ui.Pause.Visibility = if ($canPause) { 'Visible' } else { 'Collapsed' }
    $ui.Pause.Header = if ($shift.PausedAt) { '_Resume' } else { '_Pause' }
    $canEndOrUndo = $canPause -or ($shift.End -and $null -eq $shift.Hours)
    $ui.End.Visibility = if ($canEndOrUndo) { 'Visible' } else { 'Collapsed' }
    $ui.End.Header = if ($shift.End) { '_Undo end' } else { 'End _shift' }

    $weekId = Get-DayKey $s.WeekStart
    if ($previousWeek -ne $weekId -or $s.Status -eq 'Working') { $script:emeraldUntil = $null }
    if ($s.Status -ne 'Working' -and -not $state.Celebrated.ContainsKey($weekId) -and
        $script:milestoneAttempt -ne $weekId) {
        $script:milestoneAttempt = $weekId
        $next = $state.Clone()
        $next.Celebrated = $state.Celebrated.Clone()
        $next.Celebrated[$weekId] = $true
        try {
            Commit-State $next
            if ($window.IsVisible -and $previousWeek -eq $weekId -and $previousStatus -eq 'Working') {
                $script:emeraldUntil = $Now.AddSeconds(5)
                if ($state.Confetti -and [Windows.SystemParameters]::ClientAreaAnimation) { Invoke-Confetti }
            }
        } catch {
            $window.ToolTip = "Could not save weekly milestone. $($_.Exception.Message)"
        }
    }
    $appearance = if ($emeraldUntil -and $Now -lt $emeraldUntil) { 'Reached' } else { $s.Status }
    $surface = $window.Resources["${appearance}Surface"]
    if ($shell.Background -ne $surface) { $shell.Background = $surface }
    $accent = $window.Resources["${appearance}Accent"]
    if ($ui.Progress.Foreground -ne $accent) { $ui.Progress.Foreground = $accent }
    $script:previousWeek = $weekId
    $script:previousStatus = $s.Status
}

function Invoke-ShiftAction([string]$Action) {
    try {
        $now = [datetime]::Now
        $key = Get-DayKey $now
        $original = $state.Shifts[$key]
        if (-not $original -or $null -ne $original.Hours -or $original.Start -gt $now) { return }
        $shift = $original.Clone()
        if ($Action -eq 'Undo') {
            if (-not $shift.End) { return }
            $shift.End = $null
        } elseif ($shift.End) { return }
        elseif ($Action -eq 'End') {
            $shift.End = $now
            if ($shift.PausedAt) {
                $shift.Pauses = @($shift.Pauses | Where-Object { $_ }) + @(@{Start = $shift.PausedAt; End = $now})
                $shift.PausedAt = $null
            }
        } elseif ($shift.PausedAt) {
            $shift.Pauses = @($shift.Pauses | Where-Object { $_ }) + @(@{Start = $shift.PausedAt; End = $now})
            $shift.PausedAt = $null
        } else { $shift.PausedAt = $now }
        $next = $state.Clone()
        $next.Shifts = $state.Shifts.Clone()
        $next.Shifts[$key] = $shift
        Commit-State $next
        Update-Widget
    } catch { Show-Notice $_.Exception.Message }
}

#endregion

#region Desktop window positioning
function Get-WindowBounds {
    $handle = ([Windows.Interop.WindowInteropHelper]::new($window)).Handle
    $bounds = [EarningsClockNative+Rect]::new()
    if (-not [EarningsClockNative]::GetWindowRect($handle, [ref]$bounds)) { throw 'Cannot read the widget position.' }
    $bounds
}

function Limit-Window([switch]$Restore) {
    $handle = ([Windows.Interop.WindowInteropHelper]::new($window)).Handle
    $bounds = Get-WindowBounds
    if ($Restore) {
        $point = if ($null -ne $state.WindowX -and $null -ne $state.WindowY) {
            [Drawing.Point]::new($state.WindowX, $state.WindowY)
        } else { [Windows.Forms.Cursor]::Position }
        $screen = [Windows.Forms.Screen]::FromPoint($point)
    } else {
        $point = [Drawing.Point]::new($bounds.Left, $bounds.Top)
        $screen = [Windows.Forms.Screen]::FromHandle($handle)
    }
    $area = $screen.WorkingArea
    if ($Restore -and $null -eq $state.WindowX) {
        $point.X = $area.Right - ($bounds.Right - $bounds.Left) - 12
        $point.Y = $area.Bottom - ($bounds.Bottom - $bounds.Top) - 12
    }
    $left = [math]::Max($area.Left, [math]::Min($point.X, $area.Right - ($bounds.Right - $bounds.Left)))
    $top = [math]::Max($area.Top, [math]::Min($point.Y, $area.Bottom - ($bounds.Bottom - $bounds.Top)))
    if ($left -ne $bounds.Left -or $top -ne $bounds.Top) {
        [EarningsClockNative]::SetWindowPos($handle, [IntPtr]::Zero, $left, $top, 0, 0, 0x15) | Out-Null
    }
}

function Save-Position {
    $positionTimer.Stop()
    if (-not $window.IsLoaded -or $window.WindowState -ne 'Normal') { return }
    $bounds = Get-WindowBounds
    if ($bounds.Left -eq $state.WindowX -and $bounds.Top -eq $state.WindowY) { return }
    $next = $state.Clone()
    $next.WindowX = $bounds.Left
    $next.WindowY = $bounds.Top
    Commit-State $next
}

#endregion

#region Startup and smoke test
try {
    if (-not $SmokeTest) {
        try { $ownsMutex = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $ownsMutex = $true }
        if (-not $ownsMutex) { return }
    }
    $existing = $null
    $hasData = -not $SmokeTest -and (Test-Path -LiteralPath $dataPath)
    if ($hasData) {
        $existing = Import-Clixml -LiteralPath $dataPath
        if ($null -eq $existing) { throw 'The saved data is empty.' }
    }
    $state = Initialize-EarningsState $existing $PayPeriodAnchor
    $null = Get-Snapshot $state ([datetime]::Now)
    if ($hasData -and -not $existing.SchemaVersion) {
        $backup = "$dataPath.legacy-v1.bak"
        if (-not (Test-Path -LiteralPath $backup)) { [IO.File]::Copy($dataPath, $backup) }
        Save-EarningsState $dataPath $state
    }

    Add-Type -AssemblyName System.Drawing
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class EarningsClockNative
{
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")]
    public static extern bool GetWindowRect(IntPtr window, out Rect rect);

    [DllImport("user32.dll")]
    public static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int cx, int cy, uint flags);
}
'@
    $layout = [xml]$mainXaml
    $reader = [System.Xml.XmlNodeReader]::new($layout)
    try { $window = [Windows.Markup.XamlReader]::Load($reader) }
    finally { $reader.Dispose() }
    $shell = $window.FindName('Shell')
    $widget = $window.FindName('Widget')
    $particles = $window.FindName('Particles')


    $cleanup = [Windows.Threading.DispatcherTimer]::new()
    $cleanup.Interval = [timespan]::FromMilliseconds(1230)
    $cleanup.Add_Tick({
        $cleanup.Stop()
        $particles.Children.Clear()
    })
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [timespan]::FromSeconds(1)
    $timer.Add_Tick({
        try {
            Update-Widget
        } catch {
            $timer.Stop()
            Show-Notice $_.Exception.Message
        }
    })
    $positionTimer = [Windows.Threading.DispatcherTimer]::new()
    $positionTimer.Interval = [timespan]::FromMilliseconds(550)
    $positionTimer.Add_Tick({
        try { Save-Position }
        catch { $window.ToolTip = "Could not save position. $($_.Exception.Message)" }
    })
    $window.Add_LocationChanged({
        if ($window.IsLoaded -and -not $SmokeTest) {
            $positionTimer.Stop()
            $positionTimer.Start()
        }
    })
    $window.Add_Loaded({
        Limit-Window -Restore
        Limit-Window
    })
    $window.Add_SizeChanged({
        if ($window.IsLoaded) { Limit-Window }
    })
    $window.Add_SourceInitialized({
        $handle = ([Windows.Interop.WindowInteropHelper]::new($window)).Handle
        $source = [Windows.Interop.HwndSource]::FromHwnd($handle)
        $source.AddHook([Windows.Interop.HwndSourceHook]{
            param($hwnd, $message, $wParam, $lParam, [ref]$handled)
            if ($message -in 0x007E,0x001A) {
                $null = $window.Dispatcher.BeginInvoke([Action]{ Limit-Window }, [Windows.Threading.DispatcherPriority]::Background)
            }
            [IntPtr]::Zero
        })
    })
    $window.Add_MouseLeftButtonDown({
        param($sender, $eventArgs)
        if ($eventArgs.ChangedButton -eq 'Left' -and $eventArgs.ButtonState -eq 'Pressed') {
            $element = $eventArgs.OriginalSource
            while ($element -and $element -ne $window) {
                if ($element -is [Windows.Controls.Primitives.ButtonBase] -or
                    $element -is [Windows.Controls.Primitives.ScrollBar] -or
                    $element -is [Windows.Controls.Primitives.Thumb]) { return }
                $element = [Windows.Media.VisualTreeHelper]::GetParent($element)
            }
            $window.DragMove()
            Limit-Window
        }
    })
    $window.Add_Closing({
        if (-not $SmokeTest) {
            try { Save-Position }
            catch { Show-Notice "Could not save position. $($_.Exception.Message)" }
        }
    })
    $window.Add_Closed({
        $timer.Stop()
        $positionTimer.Stop()
        $cleanup.Stop()
        $particles.Children.Clear()
    })
    Set-Mode $state.Mode
    Update-Widget
    if ($SmokeTest) {
        $window.Show()
        foreach ($mode in 'Nano','Compact') {
            $state.Mode = $mode
            Set-Mode $mode
            Update-Widget
            $window.UpdateLayout()
            if ($ui.Today.Text -ne '$0.00' -or $ui.Net.Text -ne '$0.00' -or $ui.Progress.ActualWidth -le 0) {
                throw "Missing metric or progress layout in $mode."
            }
            Write-Output "$mode layout loaded and measured."
        }
        Show-Editor 'Settings'
        Show-Editor 'Hours'
        $actualDay = Get-DayKey ([datetime]::Today)
        if ($state.Deduction -ne 25 -or $state.Shifts[$actualDay].Start.Hour -ne 8) {
            throw 'The editor changes did not update the widget.'
        }
        Write-Output 'Settings validation and hours editing passed.'
        $sample = [datetime]'2026-11-18T16:00:00'
        $state.Shifts = @{'2026-11-18' = @{Start = $sample.AddHours(-8); Rate = [decimal]23}}
        $state.Baselines = @{}
        Save-EnteredHours $state 'period' ([datetime]'2026-11-08') $sample '52:00' 23
        $state.Deduction = 20
        $state.WeeklyTarget = 40
        Update-Widget $sample
        if ($ui.Today.Text -ne '$184.00' -or $ui.Net.Text -ne '$1,104.00' -or
            $ui.Week.Text -ne '32h 00m left') { throw 'The three core metrics did not match the reference scenario.' }
        Write-Output 'All three core metrics matched the reference scenario.'
        $state.WeeklyTarget = 7
        $state.Confetti = $false
        Update-Widget $sample
        if ($shell.Background -ne $window.Resources['ReachedSurface'] -or $state.Celebrated.Count -ne 1 -or
            $particles.Children.Count -ne 0 -or $ui.Week.Text -ne '+1h 00m additional') {
            throw 'Crossing the goal did not preserve the immediate additional-hours value and emerald appearance.'
        }
        $state.Mode = 'Nano'
        Set-Mode $state.Mode
        Update-Widget $sample.AddSeconds(4)
        if ($shell.Background -ne $window.Resources['ReachedSurface'] -or $state.Celebrated.Count -ne 1) {
            throw 'Mode switch did not preserve the weekly goal state.'
        }
        Update-Widget $sample.AddSeconds(5)
        if ($shell.Background -ne $window.Resources['AdditionalSurface'] -or $ui.Week.Text -ne '+1h 00m') {
            throw 'Additional hours did not show the champagne state.'
        }
        $state.Mode = 'Compact'
        Set-Mode $state.Mode
        Update-Widget $sample.AddSeconds(5)
        Write-Output 'Weekly goal, mode switching, and additional hours passed.'

        $state.Shifts['2026-11-18'] = @{ Hours = [decimal]24; Rate = [decimal]1000000000 }
        $state.Baselines['week/2026-11-16'] = @{ Hours = [decimal]24; Cutoff = '2026-11-16'; Rate = 1000000000 }
        $state.Baselines['period/2026-11-08'] = @{ Hours = [decimal]216; Cutoff = '2026-11-16'; Rate = 1000000000 }
        foreach ($mode in 'Nano','Compact') {
            $state.Mode = $mode
            Set-Mode $mode
            foreach ($target in 168,48,0.01) {
                $state.WeeklyTarget = [decimal]$target
                Update-Widget $sample.AddSeconds(6)
                $window.UpdateLayout()
                $layoutBounds = [Windows.Rect]::new(0, 0, $widget.ActualWidth, $widget.ActualHeight)
                $menuBounds = $ui.Overflow.TransformToAncestor($widget).TransformBounds(
                    [Windows.Rect]::new(0, 0, $ui.Overflow.ActualWidth, $ui.Overflow.ActualHeight))
                if (-not $layoutBounds.Contains($menuBounds)) { throw "Overflow button is clipped in $mode." }
                $textBounds = @()
                foreach ($key in 'TodayCaption','Today','WeekCaption','Week','Total','NetCaption','Net') {
                    $element = $ui[$key]
                    if (-not $element) { continue }
                    $probe = New-Text $element.Text $element.FontSize
                    $probe.FontFamily = $element.FontFamily
                    $probe.FontWeight = $element.FontWeight
                    [Windows.Media.TextOptions]::SetTextFormattingMode($probe, [Windows.Media.TextOptions]::GetTextFormattingMode($element))
                    $probe.Measure([Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
                    if ($probe.DesiredSize.Width -gt $element.ActualWidth + 1) { throw "$key is clipped in $mode." }
                    $bounds = $element.TransformToAncestor($widget).TransformBounds(
                        [Windows.Rect]::new(0, 0, $probe.DesiredSize.Width, $element.ActualHeight))
                    $overlap = @($menuBounds) + $textBounds | Where-Object {
                        [math]::Min($_.Right, $bounds.Right) - [math]::Max($_.Left, $bounds.Left) -gt 0.1 -and
                        [math]::Min($_.Bottom, $bounds.Bottom) - [math]::Max($_.Top, $bounds.Top) -gt 0.1
                    }
                    if (-not $layoutBounds.Contains($bounds) -or $overlap) {
                        throw "$key does not fit its space in $mode."
                    }
                    $textBounds += $bounds
                }
            }
        }
        $dpi = [Windows.Media.VisualTreeHelper]::GetDpi($window)
        Write-Output "Large amounts, weekly labels, and overflow fit in both layouts at $($dpi.PixelsPerInchX) DPI."
        Invoke-Confetti
        if ($particles.Children.Count -ne 22) { throw 'Confetti was not created.' }
        $frame = [Windows.Threading.DispatcherFrame]::new()
        $settle = [Windows.Threading.DispatcherTimer]::new()
        $settle.Interval = [timespan]::FromMilliseconds(1450)
        $settle.Add_Tick({ $settle.Stop(); $frame.Continue = $false })
        $settle.Start()
        [Windows.Threading.Dispatcher]::PushFrame($frame)
        if ($particles.Children.Count) { throw 'Confetti cleanup did not run.' }
        Write-Output 'Confetti creation and cleanup passed.'
        $window.Close()
    } else {
        $timer.Start()
        $window.ShowDialog() | Out-Null
    }
} catch {
    if ($SmokeTest) { throw }
    Show-Notice "Earnings Clock could not start. The settings file is at $dataPath.`n`n$($_.Exception.Message)"
    exit 1
} finally {
    if ($ownsMutex) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
#endregion
