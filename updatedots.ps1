#Requires -Version 5.1
<#
.SYNOPSIS
Checks GitHub for dotfile updates and installs them: the Windows counterpart
of bash/updatedots.sh. Run hourly, with no window, by the "dotfiles update"
scheduled task that install.ps1 creates.

.DESCRIPTION
Fetches the clone's upstream branch, and fast-forwards to it if every new
commit is signed by my YubiKey key, then runs install.ps1.

Other commits (unsigned, GitHub web editor, another key) need a yes: a dialog
lists them, with Install them / Show changes / Not now. It stays on top but
never takes keyboard focus, so only a click answers it, and it says "not now"
by itself after 10 minutes. An update you said no to isn't asked about again
until it changes; run with -Review to look at it again. A commit with a bad
(tampered) signature is never installed.

The results that need you (an update installed, refused or failing) also show
a Windows notification. Everything is logged to updatedots.log next to this
script. Never prompts in the console unless run with -Review.

.PARAMETER Repo
The clone to update, for testing. By default, this script's folder.

.PARAMETER Review
Check now and ask in the console, with no time limit, even about an update
you already said no to (like dots-update on Linux).

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File $HOME\.config\updatedots.ps1 -Review
#>
[CmdletBinding()]
param(
    [switch]$Review,
    # The clone to update (for testing): this script's folder by default
    [string]$Repo
)
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
# Not as the parameter's default: $PSScriptRoot is empty there in PowerShell 5.1
if (-not $Repo) { $Repo = $PSScriptRoot }

# Run with no window, so an unexpected error must reach the log
trap {
    $f = if (Get-Variable LogFile -Scope Script -ErrorAction SilentlyContinue) { $script:LogFile }
         else { Join-Path $env:LOCALAPPDATA 'dotfiles\updatedots.log' }
    try { Add-Content -LiteralPath $f -Value ('{0} FAILED: {1}' -f (Get-Date -Format 's'), $_) } catch { }
    exit 1
}

$SigningKey = 'B2F2233ED69E7BF1D0457933C30C3D97C4471A2F'
$FetchTimeoutSeconds = 30
$AskTimeoutSeconds = 600
# Most commits the change log lists after an update (the rest are counted)
$ChangeLogMax = 20
$StateDir = Join-Path $env:LOCALAPPDATA 'dotfiles'
$DeclinedFile = Join-Path $StateDir 'declined-update'
$NotifiedFile = Join-Path $StateDir 'notified-update'
$Repo = (Resolve-Path -LiteralPath $Repo).Path
$LogFile = Join-Path $Repo 'updatedots.log'
$Title = 'Dotfiles update'
# PowerShell's own app ID, so notifications work without registering one
$ToastAppId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-Log([string]$Message) {
    $line = '{0} {1}' -f (Get-Date -Format 's'), $Message
    Write-Host $line
    if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 1MB) {
        Move-Item -LiteralPath $LogFile -Destination "$LogFile.old" -Force
    }
    [IO.File]::AppendAllText($LogFile, "$line`r`n", $Utf8NoBom)
}

# Runs git without its stderr becoming a terminating error; output lines
function Invoke-Git([string[]]$Arguments) {
    $ErrorActionPreference = 'Continue'
    & $script:Git -C $Repo @Arguments 2>&1 | ForEach-Object { "$_" }
}

function Show-Notification([string]$Text) {
    Write-Log "Notify: $($Text -replace "`n", ' / ')"
    try {
        $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        $null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $xml.LoadXml('<toast><visual><binding template="ToastGeneric"><text>' +
            [Security.SecurityElement]::Escape($Title) + '</text><text>' +
            [Security.SecurityElement]::Escape($Text) + '</text></binding></visual></toast>')
        $toast = New-Object Windows.UI.Notifications.ToastNotification $xml
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($ToastAppId).Show($toast)
    } catch {
        Write-Log "Couldn't show a notification: $($_.Exception.Message)"
    }
}

# Notifies once per upstream commit and message, so hourly runs don't repeat it
function Show-NotificationOnce([string]$Key, [string]$Text) {
    $seen = if (Test-Path -LiteralPath $NotifiedFile) { [IO.File]::ReadAllText($NotifiedFile).Trim() } else { '' }
    if ($seen -eq $Key) { Write-Log "Already notified: $Text"; return }
    Show-Notification $Text
    [IO.File]::WriteAllText($NotifiedFile, $Key, $Utf8NoBom)
}

# Each commit in $Range not signed by my key, as "STATUS<TAB>description"
function Get-UntrustedCommits([string]$Range) {
    # %GP last: Windows gpg ends it with a CR, which PowerShell would split on
    foreach ($line in Invoke-Git @('log', '--format=%G?|%h %an: %s|%GP', $Range)) {
        if (-not $line) { continue }
        $status, $rest = $line -split '\|', 2
        $cut = $rest.LastIndexOf('|')
        $fpr = $rest.Substring($cut + 1).Trim()
        $rest = $rest.Substring(0, $cut)
        # G = good and trusted, U = good but no trust set; the key is pinned
        if (($status -eq 'G' -or $status -eq 'U') -and $fpr -eq $SigningKey) { continue }
        $why = switch ($status) {
            'N' { 'unsigned' }
            { $_ -in 'G', 'U' } { 'signed by another key' }
            'E' { 'signed by an unknown key (e.g. GitHub web editor)' }
            { $_ -in 'X', 'Y' } { 'signed with an expired key' }
            'R' { 'signed with a revoked key' }
            'B' { 'BAD SIGNATURE' }
            default { "signature status $status" }
        }
        "$status`t$rest [$why]"
    }
}

function Show-Changes([string]$Range) {
    $file = Join-Path $StateDir 'update-changes.txt'
    [IO.File]::WriteAllText($file, ((Invoke-Git @('log', '-p', '--stat', $Range)) -join "`r`n"), $Utf8NoBom)
    Start-Process notepad.exe -ArgumentList "`"$file`""
}

# Asks whether to install the commits in $Range; $true to install.
# Console with -Review (no time limit); otherwise Show-UpdateDialog.
function Confirm-Untrusted([string]$Range, [string[]]$Listed) {
    $list = ($Listed | Select-Object -First 15) -join "`n"
    if ($Listed.Count -gt 15) { $list += "`n... and $($Listed.Count - 15) more" }
    if ($Review) {
        while ($true) {
            $answer = Read-Host 'Install them? [y/N/d=show diff]'
            switch -Regex ($answer) {
                '^[Yy]' { return $true }
                '^[Dd]' { Invoke-Git @('log', '-p', '--stat', $Range) | Out-Host }
                default { return $false }
            }
        }
    }
    return Show-UpdateDialog $Range ($list -replace "`n", "`r`n")
}

# A window that stays on top but never takes keyboard focus, so typing
# elsewhere can't answer it: only a click on one of its buttons does
$NoFocusFormCode = @'
using System.Windows.Forms;
public class DotfilesNoFocusForm : Form {
    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams {
        get {
            CreateParams cp = base.CreateParams;
            cp.ExStyle |= 0x08000000 | 0x00000008;   // WS_EX_NOACTIVATE | WS_EX_TOPMOST
            return cp;
        }
    }
}
'@

# The dialog: Install / Show changes / Not now. "Not now" by itself after
# $AskTimeoutSeconds, unless "Show changes" was clicked. $true to install.
function Show-UpdateDialog([string]$Range, [string]$List) {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    if (-not ('DotfilesNoFocusForm' -as [type])) {
        Add-Type -TypeDefinition $NoFocusFormCode -ReferencedAssemblies System.Windows.Forms, System.Drawing
    }
    [Windows.Forms.Application]::EnableVisualStyles()
    $script:DialogInstall = $false
    $script:DialogRemaining = $AskTimeoutSeconds

    $form = New-Object DotfilesNoFocusForm
    $form.Text = $Title
    $form.Font = New-Object Drawing.Font('Segoe UI', 9)
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.StartPosition = 'CenterScreen'
    $form.AutoSize = $true
    $form.AutoSizeMode = 'GrowAndShrink'
    $form.Padding = New-Object Windows.Forms.Padding(12)

    $layout = New-Object Windows.Forms.FlowLayoutPanel
    $layout.FlowDirection = 'TopDown'
    $layout.AutoSize = $true
    $layout.WrapContents = $false
    $form.Controls.Add($layout)

    $message = New-Object Windows.Forms.Label
    $message.AutoSize = $true
    $message.MaximumSize = New-Object Drawing.Size(640, 0)
    $message.UseMnemonic = $false
    $message.Text = "The dotfiles update in ~/.config has commits not signed by your key:`r`n`r`n$List"
    $layout.Controls.Add($message)

    $countdown = New-Object Windows.Forms.Label
    $countdown.AutoSize = $true
    $countdown.Margin = New-Object Windows.Forms.Padding(3, 12, 3, 3)
    $layout.Controls.Add($countdown)

    $buttons = New-Object Windows.Forms.FlowLayoutPanel
    $buttons.AutoSize = $true
    $buttons.Margin = New-Object Windows.Forms.Padding(0, 12, 0, 0)
    $layout.Controls.Add($buttons)
    $install = New-Object Windows.Forms.Button
    $show = New-Object Windows.Forms.Button
    $later = New-Object Windows.Forms.Button
    foreach ($b in @(@($install, 'Install them'), @($show, 'Show changes'), @($later, 'Not now'))) {
        $b[0].Text = $b[1]
        $b[0].UseMnemonic = $false   # no Alt+letter shortcuts
        $b[0].AutoSize = $true
        $b[0].MinimumSize = New-Object Drawing.Size(110, 30)
        $buttons.Controls.Add($b[0])
    }

    $updateCountdown = {
        $m = [int][Math]::Floor($script:DialogRemaining / 60); $s = $script:DialogRemaining % 60
        $countdown.Text = 'Not now, by itself, in {0}:{1:00}. Only a click answers this.' -f $m, $s
    }
    & $updateCountdown
    $timer = New-Object Windows.Forms.Timer
    $timer.Interval = 1000
    $timer.Add_Tick({
        $script:DialogRemaining--
        if ($script:DialogRemaining -le 0) { $timer.Stop(); $form.Close() } else { & $updateCountdown }
    })
    $install.Add_Click({ $script:DialogInstall = $true; $timer.Stop(); $form.Close() })
    $show.Add_Click({
        $timer.Stop()
        $countdown.Text = 'No time limit now: choose when you have looked at the changes.'
        Show-Changes $Range
    })
    $later.Add_Click({ $timer.Stop(); $form.Close() })   # also the X button: not now

    $timer.Start()
    try { [Windows.Forms.Application]::Run($form) }
    finally { $timer.Dispose(); $form.Dispose() }
    return $script:DialogInstall
}

# --- start

New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
$Git = (Get-Command git.exe -ErrorAction SilentlyContinue)
if (-not $Git) { Write-Log 'git.exe is not on PATH, not checking'; exit 1 }
$Git = $Git.Source

# Only one check at a time (the task, and -Review from a console)
$mutex = New-Object System.Threading.Mutex($false, 'Local\dotfiles-updatedots')
try { $owned = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $owned) { Write-Log 'Another update check is running, skipping'; exit 0 }

try {
    Write-Log "=== Checking $Repo for updates$(if ($Review) { ' (review)' })"

    # Report local changes, as bash/updatedots.sh does
    $null = Invoke-Git @('update-index', '-q', '--ignore-submodules', '--refresh')
    $null = Invoke-Git @('diff-files', '--quiet', '--ignore-submodules')
    if ($LASTEXITCODE) { Write-Log 'You have unstaged changes in ~/.config' }
    $null = Invoke-Git @('diff-index', '--cached', '--quiet', '--ignore-submodules', 'HEAD', '--')
    if ($LASTEXITCODE) { Write-Log 'You have uncommitted changes in ~/.config' }
    $unpushed = (Invoke-Git @('rev-list', '--count', '@{upstream}..HEAD')) -join ''
    if ($unpushed -match '^\d+$' -and [int]$unpushed -gt 0) { Write-Log "You have $unpushed unpublished commit(s) in ~/.config" }

    # Fetch, without prompting for credentials, given up after a time limit
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Git
    $psi.Arguments = "-C `"$Repo`" -c credential.helper= fetch -q"
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true
    $psi.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    $psi.EnvironmentVariables['GCM_INTERACTIVE'] = 'never'
    $fetch = [Diagnostics.Process]::Start($psi)
    $errTask = $fetch.StandardError.ReadToEndAsync()
    if (-not $fetch.WaitForExit($FetchTimeoutSeconds * 1000)) {
        $fetch.Kill()
        Write-Log "Couldn't reach GitHub within $FetchTimeoutSeconds s; will try again next run"
        exit 0
    }
    if ($fetch.ExitCode) {
        Write-Log "Couldn't fetch ($($errTask.Result.Trim())); will try again next run"
        exit 0
    }

    $upstream = (Invoke-Git @('rev-parse', '-q', '--verify', '@{upstream}')) -join ''
    if ($LASTEXITCODE -or -not $upstream) { Write-Log '~/.config has no upstream branch, not updating'; exit 0 }
    $range = "HEAD..$upstream"
    $count = [int]((Invoke-Git @('rev-list', '--count', $range)) -join '')
    if (-not $count) { Write-Log 'No update to dotfiles'; exit 0 }
    Write-Log "$count new commit(s) upstream, up to $($upstream.Substring(0, 7))"

    $untrusted = @(Get-UntrustedCommits $range)
    if ($untrusted.Count) {
        $listed = @($untrusted | ForEach-Object { ($_ -split "`t", 2)[1] })
        $listed | ForEach-Object { Write-Log "  not signed by your key: $_" }
        if (@($untrusted | Where-Object { $_ -like "B`t*" }).Count) {
            Write-Log 'Refusing to install: a commit has a BAD signature'
            Show-NotificationOnce "bad $upstream" ('Update NOT installed: a commit has a BAD signature. ' +
                'Investigate ~/.config before pulling (see updatedots.log).')
            exit 1
        }
        $declined = if (Test-Path -LiteralPath $DeclinedFile) { [IO.File]::ReadAllText($DeclinedFile).Trim() } else { '' }
        if ($declined -eq $upstream -and -not $Review) {
            Write-Log 'You said no to this update before: not asking again (run updatedots.ps1 -Review)'
            exit 0
        }
        if (-not (Confirm-Untrusted $range $listed)) {
            [IO.File]::WriteAllText($DeclinedFile, $upstream, $Utf8NoBom)
            Write-Log 'Update NOT installed. Run updatedots.ps1 -Review to look at it again.'
            exit 0
        }
        Write-Log 'You said yes to installing them'
    }

    # Exactly the commit that was checked, not whatever is upstream now
    $oldHead = (Invoke-Git @('rev-parse', 'HEAD')) -join ''
    $out = Invoke-Git @('merge', '--ff-only', '-q', $upstream)
    if ($LASTEXITCODE) {
        Write-Log "Couldn't fast-forward ~/.config: $($out -join '; ')"
        Show-NotificationOnce "ff $upstream" ("Couldn't install the update: ~/.config has local changes or has diverged. " +
            'See updatedots.log.')
        exit 1
    }
    Remove-Item -LiteralPath $DeclinedFile -ErrorAction SilentlyContinue
    Write-Log 'Dotfiles have been updated, running install.ps1'
    $ErrorActionPreference = 'Continue'
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $Repo 'install.ps1') 2>&1 |
        ForEach-Object { Write-Log "  $_" }
    $installExit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    # Change log, as on Linux: the same layout as the not-signed-by-your-key list
    $changes = @(Invoke-Git @('log', '--format=%h %an: %s', '-n', $ChangeLogMax, "$oldHead..HEAD") |
        Where-Object { $_ })
    Write-Log "Dotfile update installed $count commit(s):"
    $changes | ForEach-Object { Write-Log "  $_" }
    if ($count -gt $ChangeLogMax) {
        Write-Log "  ... and $($count - $ChangeLogMax) more: git -C ~/.config log $($oldHead.Substring(0, 7))..HEAD"
    }
    # The notification has room for a few subjects only; the log has them all
    $shown = @($changes | Select-Object -First 3 | ForEach-Object { '- ' + ($_ -replace '^\S+ [^:]*: ', '') })
    if ($count -gt $shown.Count) { $shown += "and $($count - $shown.Count) more (see updatedots.log)" }
    $summary = $shown -join "`n"
    if ($installExit) {
        Show-Notification "Updated ~/.config ($count commit(s)), but install.ps1 reported a problem: see install.log.`n$summary"
        exit 1
    }
    Show-Notification "Updated and installed ~/.config ($count new commit(s)):`n$summary"
} finally {
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
