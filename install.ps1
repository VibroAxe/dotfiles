#Requires -Version 5.1
<#
.SYNOPSIS
Puts the dotfiles' ssh, git and gpg config into place on Windows, for the
clone at %USERPROFILE%\.config. No administrator rights are needed.

.DESCRIPTION
The Windows counterpart of installdots.sh. It never prompts and is safe to run
again: each step checks first and changes only what is missing. A file it
changes is first copied to <name>.pre-dotfiles.<timestamp>; ACLs it changes
are saved with icacls /save under %LOCALAPPDATA%\dotfiles-install. Everything
it does is logged to install.log next to this script.

 1. ssh: ~/.ssh/config becomes a one-line Include of ssh/config.windows, and
    ~/.ssh and ~/.config/ssh get owner-only ACLs (you and SYSTEM), as
    Win32-OpenSSH rejects config files others can write.
 2. git: the top of ~/.gitconfig includes git/identity then git/config.windows
    (git reads git/config by itself). Settings in ~/.gitconfig that only repeat
    what those files set are removed; real per-machine overrides are kept.
 3. git: this repo uses its tracked hooks (core.hooksPath = .githooks), and
    ShellCheck, which the pre-commit hook runs, is installed for this user
    with winget if it is missing.
 4. git: lists repos under your home folder whose working tree has CRLF files
    that are LF in the repo. With -FixLineEndings, checks those files out
    again as LF, only in repos with nothing uncommitted.
 5. gpg: imports the YubiKey card stub, trusts the key ultimately, makes sure
    gpg-agent.conf has enable-win32-openssh-support (so the YubiKey serves
    ssh through the openssh-ssh-agent pipe) and checks the card.
 6. A shortcut in the Startup folder starts gpg-agent at sign-in.
 7. Checks the Windows ssh-agent service is stopped and disabled (it would
    hold the pipe). Only reports: changing it needs administrator rights.
 8. yk-touch-notifier-windows: installs the latest release if it is missing.
    It updates itself once installed.
 9. Updates: this clone fetches over HTTPS (no YubiKey needed) and pushes over
    ssh, and a "dotfiles update" scheduled task runs updatedots.ps1 with no
    window at sign-in and hourly (see updatedots.ps1).
10. Claude Code: ~/.claude becomes a junction to claude/ in this repo, as on
    Linux, after everything already in ~/.claude is merged in (the original
    is kept as ~/.claude.pre-dotfiles.<timestamp>). Only done while Claude
    isn't running. jq, which the shared status line needs, is installed with
    winget if it is missing.

.PARAMETER FixLineEndings
Step 4: check out again the CRLF files of clean repos, as LF.

.PARAMETER SkipShellCheck
Step 3: don't install ShellCheck.

.PARAMETER SkipYkTouchNotifier
Step 8: don't install yk-touch-notifier-windows.

.PARAMETER SkipJq
Step 10: don't install jq.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File $HOME\.config\install.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$FixLineEndings,
    [switch]$SkipShellCheck,
    [switch]$SkipYkTouchNotifier,
    [switch]$SkipJq
)
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Repo = $PSScriptRoot
$UserHome = $env:USERPROFILE
$Stamp = Get-Date -Format 'yyyyMMddHHmmss'
$LogFile = Join-Path $Repo 'install.log'
$AclBackupDir = Join-Path $env:LOCALAPPDATA 'dotfiles-install'
$KeyFpr = 'B2F2233ED69E7BF1D0457933C30C3D97C4471A2F'
$SshExe = 'C:\Windows\System32\OpenSSH\ssh.exe'
$SshAddExe = 'C:\Windows\System32\OpenSSH\ssh-add.exe'
$GnuPGBin = 'C:\Program Files\GnuPG\bin'
$GpgExe = Join-Path $GnuPGBin 'gpg.exe'
$GpgconfExe = Join-Path $GnuPGBin 'gpgconf.exe'
$GpgConnectExe = Join-Path $GnuPGBin 'gpg-connect-agent.exe'
$YkProduct = 'yk-touch-notifier-windows'
$YkDir = Join-Path $env:LOCALAPPDATA "Programs\$YkProduct"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:Cmdlet = $PSCmdlet
$script:Changes = 0
$script:Warnings = 0
$script:Failures = 0

# --- helpers

function Write-Log([string]$Message, [string]$Level = 'INFO') {
    $line = '{0} {1,-5} {2}' -f (Get-Date -Format 's'), $Level, $Message
    switch ($Level) {
        'WARN'  { Write-Warning $Message; $script:Warnings++ }
        'ERROR' { Write-Host $line -ForegroundColor Red }
        default { Write-Host $line }
    }
    # Written directly, so that -WhatIf still logs
    [IO.File]::AppendAllText($LogFile, "$line`r`n", $Utf8NoBom)
}

# True if the change should go ahead (false under -WhatIf); counts it
function Approve-Change([string]$Target, [string]$Action) {
    if ($script:Cmdlet.ShouldProcess($Target, $Action)) {
        Write-Log "$Action : $Target" 'DO'
        $script:Changes++
        return $true
    }
    Write-Log "WhatIf: $Action : $Target" 'SKIP'
    return $false
}

# Copies a file to <file>.pre-dotfiles.<timestamp> before it is changed
function Backup-File([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $dest = "$Path.pre-dotfiles.$Stamp"
    # Once per run: a later change in the same run must not replace the original
    if (Test-Path -LiteralPath $dest) { return }
    Copy-Item -LiteralPath $Path -Destination $dest
    Write-Log "Backed up $Path to $dest"
}

# Runs a program without letting its stderr turn into a terminating error.
# Returns its output lines; the exit code is in $LASTEXITCODE.
function Invoke-Program([string]$Exe, [string[]]$Arguments) {
    $ErrorActionPreference = 'Continue'
    $out = & $Exe @Arguments 2>&1 | ForEach-Object { "$_" }
    return $out
}

function Write-TextFile([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, $Utf8NoBom)
}

# Runs one step; a failure is logged and the next step still runs
function Invoke-Step([string]$Name, [scriptblock]$Body) {
    Write-Log "--- $Name"
    try { & $Body }
    catch {
        $script:Failures++
        Write-Log "$Name failed: $($_.Exception.Message)" 'ERROR'
    }
}

$UserSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$SystemSid = 'S-1-5-18'

# Owner-only: inheritance off, you and SYSTEM full control and nobody else,
# children inheriting it. Win32-OpenSSH also accepts SYSTEM.
function Test-OwnerOnly([string]$Path) {
    $acl = Get-Acl -LiteralPath $Path
    if (-not $acl.AreAccessRulesProtected) { return $false }
    $sids = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
        ForEach-Object { $_.IdentityReference.Value } | Sort-Object -Unique)
    if (@($sids | Where-Object { $_ -ne $UserSid -and $_ -ne $SystemSid }).Count) { return $false }
    if ($sids -notcontains $UserSid) { return $false }
    # Children must not add anyone either
    foreach ($child in Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue) {
        $childSids = $child.GetAccessControl().GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
            ForEach-Object { $_.IdentityReference.Value }
        if (@($childSids | Where-Object { $_ -ne $UserSid -and $_ -ne $SystemSid }).Count) { return $false }
    }
    return $true
}

function Set-OwnerOnly([string]$Path) {
    if (Test-OwnerOnly $Path) { Write-Log "ACL already owner-only: $Path"; return }
    if (-not (Approve-Change $Path 'Set owner-only ACL (you and SYSTEM)')) { return }
    New-Item -ItemType Directory -Force -Path $AclBackupDir | Out-Null
    $save = Join-Path $AclBackupDir ('{0}.{1}.acl' -f ($Path -replace '[\\/:]', '_'), $Stamp)
    $null = Invoke-Program icacls.exe @($Path, '/save', $save, '/T', '/C', '/Q')
    if ($LASTEXITCODE) { throw "icacls /save failed for $Path" }
    Write-Log "Saved the old ACLs to $save (restore: icacls `"$(Split-Path $Path)`" /restore `"$save`")"
    $out = Invoke-Program icacls.exe @($Path, '/inheritance:r', '/grant:r',
        "*${UserSid}:(OI)(CI)F", "*${SystemSid}:(OI)(CI)F", '/Q')
    if ($LASTEXITCODE) { throw "icacls failed for ${Path}: $out" }
    # Remove anyone else given rights on the folder itself
    $acl = Get-Acl -LiteralPath $Path
    foreach ($rule in $acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier])) {
        $sid = $rule.IdentityReference.Value
        if ($sid -ne $UserSid -and $sid -ne $SystemSid) {
            $null = Invoke-Program icacls.exe @($Path, '/remove:g', "*$sid", '/Q')
        }
    }
    # Children: back to inheriting from the folder only
    $null = Invoke-Program icacls.exe @((Join-Path $Path '*'), '/reset', '/T', '/C', '/Q')
}

# --- start

Write-Log "=== install.ps1 from $Repo$(if ($WhatIfPreference) { ' (WhatIf: no changes)' })"
if ($Repo -ne (Join-Path $UserHome '.config')) {
    Write-Log "This clone is at $Repo, not $UserHome\.config: the ssh and git config refer to ~/.config" 'WARN'
}
foreach ($exe in $SshExe, $GpgExe, $GpgconfExe) {
    if (-not (Test-Path -LiteralPath $exe)) { Write-Log "Not found: $exe" 'WARN' }
}
$Git = (Get-Command git.exe -ErrorAction SilentlyContinue)
if (-not $Git) { throw 'git.exe is not on PATH: install Git for Windows first.' }
$Git = $Git.Source
if ($env:GIT_CONFIG_GLOBAL) {
    Write-Log "GIT_CONFIG_GLOBAL is set ($env:GIT_CONFIG_GLOBAL), so git ignores ~/.gitconfig" 'WARN'
}

# --- 1. ssh

Invoke-Step 'ssh: ~/.ssh/config' {
    $sshDir = Join-Path $UserHome '.ssh'
    $config = Join-Path $sshDir 'config'
    $stub = "# Written by install.ps1 in the dotfiles (~/.config): the real config is there.`n" +
        "Include ~/.config/ssh/config.windows`n"
    if (-not (Test-Path -LiteralPath $sshDir)) {
        if (Approve-Change $sshDir 'Create folder') { New-Item -ItemType Directory -Path $sshDir | Out-Null }
    }
    $item = Get-Item -LiteralPath $config -Force -ErrorAction SilentlyContinue
    if ($item -and $item.PSIsContainer) { throw "$config is a folder; move it out of the way and run again" }
    if ($item -and $item.LinkType) {
        Write-Log "$config is a $($item.LinkType) to $($item.Target); leaving it" 'WARN'
    } elseif ($item -and ((Get-Content -LiteralPath $config -Raw) -replace "`r", '') -eq $stub) {
        Write-Log "$config already includes ssh/config.windows"
    } elseif (Approve-Change $config 'Write one-line Include of ~/.config/ssh/config.windows') {
        Backup-File $config
        Write-TextFile $config $stub
    }
    $oldLink = Join-Path $sshDir 'config.d'
    if (Test-Path -LiteralPath $oldLink) {
        Write-Log "$oldLink is no longer used (ssh/config.windows includes ~/.config/ssh/config.d directly); you can remove it"
    }
}

Invoke-Step 'ssh: owner-only ACLs' {
    foreach ($dir in (Join-Path $UserHome '.ssh'), (Join-Path $Repo 'ssh')) {
        if (Test-Path -LiteralPath $dir) { Set-OwnerOnly $dir }
    }
    if (-not $WhatIfPreference) {
        $out = @(Invoke-Program $SshExe @('-G', 'localhost'))
        $bad = @($out | Where-Object { $_ -match 'Bad (owner|permissions)|UNPROTECTED|Could not' })
        if ($LASTEXITCODE -or $bad.Count) { Write-Log "ssh -G rejects the config: $($bad -join '; ')" 'WARN' }
        else { Write-Log 'ssh reads the config without complaint' }
    }
}

# --- 2. ~/.gitconfig

Invoke-Step 'git: ~/.gitconfig includes' {
    $gc = Join-Path $UserHome '.gitconfig'
    $want = @('~/.config/git/identity', '~/.config/git/config.windows')
    if (-not (Test-Path -LiteralPath $gc)) {
        if (Approve-Change $gc 'Create') { Write-TextFile $gc '' }
        else { return }
    }
    $have = @(Invoke-Program $Git @('config', '--file', $gc, '--get-all', 'include.path'))
    $missing = @($want | Where-Object { $have -notcontains $_ })
    if (-not $missing.Count) { Write-Log "$gc already includes $($want -join ' and ')" }
    elseif (Approve-Change $gc "Include $($missing -join ' and ') at the top") {
        Backup-File $gc
        $text = [IO.File]::ReadAllText($gc)
        $nl = if ($text -match "`r`n") { "`r`n" } else { "`n" }
        $idLine = '(?m)^\s*path\s*=\s*~/\.config/git/identity\s*$'
        $winLine = '(?m)^\s*path\s*=\s*~/\.config/git/config\.windows\s*$'
        if ($missing.Count -eq 2) {
            $text = "[include]$nl`tpath = $($want[0])$nl`tpath = $($want[1])$nl" + $text
        } elseif ($missing[0] -eq $want[1]) {
            # identity is there: config.windows straight after it
            $m = [regex]::Match($text, $idLine)
            $text = $text.Insert($m.Index + $m.Length, "$nl`tpath = $($want[1])")
        } else {
            # config.windows is there: identity straight before it
            $m = [regex]::Match($text, $winLine)
            $text = $text.Insert($m.Index, "`tpath = $($want[0])$nl")
        }
        Write-TextFile $gc $text
    }
}

Invoke-Step 'git: settings in ~/.gitconfig that repeat the repo' {
    $gc = Join-Path $UserHome '.gitconfig'
    if (-not (Test-Path -LiteralPath $gc)) { return }
    # What the repo's files give on their own, later files winning
    $repoFiles = 'config', 'identity', 'config.windows' | ForEach-Object { Join-Path $Repo "git\$_" }
    $mine = @(Invoke-Program $Git @('config', '--file', $gc, '--list', '--name-only') |
        Where-Object { $_ -and $_ -ne 'include.path' })
    $backedUp = $false
    foreach ($key in ($mine | Group-Object | Where-Object Count -eq 1 | Select-Object -ExpandProperty Name)) {
        $value = (Invoke-Program $Git @('config', '--file', $gc, '--get', $key)) -join "`n"
        $repoValue = $null
        foreach ($f in $repoFiles) {
            $v = Invoke-Program $Git @('config', '--file', $f, '--get', $key)
            if ($LASTEXITCODE -eq 0) { $repoValue = $v -join "`n" }
        }
        if ($null -eq $repoValue) { Write-Log "Kept $key = $value (not set by the repo)" }
        elseif ($repoValue -cne $value) { Write-Log "Kept $key = ${value}: overrides the repo's $repoValue" 'WARN' }
        elseif (Approve-Change $gc "Remove $key = $value (the repo sets the same)") {
            if (-not $backedUp) { Backup-File $gc; $backedUp = $true }
            $null = Invoke-Program $Git @('config', '--file', $gc, '--unset', $key)
            # Drop the section if that emptied it
            $section = $key.Substring(0, $key.LastIndexOf('.'))
            $null = Invoke-Program $Git @('config', '--file', $gc, '--get-regexp', ('^' + [regex]::Escape($section) + '\.'))
            if ($LASTEXITCODE -eq 1) { $null = Invoke-Program $Git @('config', '--file', $gc, '--remove-section', $section) }
        }
    }
}

# --- 3. hooks

Invoke-Step 'git: hooks for this repo' {
    $current = (Invoke-Program $Git @('-C', $Repo, 'config', '--local', '--get', 'core.hooksPath')) -join ''
    if ($current -eq '.githooks') { Write-Log 'core.hooksPath is already .githooks' }
    elseif (Approve-Change $Repo 'Set core.hooksPath = .githooks') {
        $null = Invoke-Program $Git @('-C', $Repo, 'config', 'core.hooksPath', '.githooks')
    }
}

# $Exe on PATH, or on the saved PATH (installed since this session started);
# $null if neither
function Find-Tool([string]$Exe) {
    $cmd = Get-Command $Exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    foreach ($scope in 'User', 'Machine') {
        foreach ($dir in ([Environment]::GetEnvironmentVariable('PATH', $scope) -split ';')) {
            if (-not $dir) { continue }
            $path = Join-Path ([Environment]::ExpandEnvironmentVariables($dir)) $Exe
            if (Test-Path -LiteralPath $path) { return $path }
        }
    }
    return $null
}

# Installs winget package $Id for this user (no admin rights) unless $Exe is
# already there. $Without says what doesn't work without it.
function Install-Tool([string]$Name, [string]$Exe, [string]$Id, [string]$Without) {
    $found = Find-Tool $Exe
    if ($found) {
        $version = @(@(Invoke-Program $found @('--version')) -match '\d+\.\d+')[0]
        Write-Log "$Name is installed: $found ($version)"
        return
    }
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $winget) { Write-Log "$Name is missing and winget is not available: $Without" 'WARN'; return }
    if (-not (Approve-Change $Id "Install $Name for this user with winget")) { return }
    $out = @(Invoke-Program $winget.Source @('install', '--id', $Id, '--exact', '--scope', 'user',
        '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity'))
    $out | Where-Object { $_ -match '\w' } | ForEach-Object { Write-Log "  $_" }
    if ($LASTEXITCODE) { throw "winget install $Id exited with $LASTEXITCODE" }
    if (Find-Tool $Exe) { Write-Log "$Name installed: open a new terminal (or restart apps) so they pick up the new PATH" }
    else { Write-Log "winget says $Name installed, but $Exe is not on the user PATH: $Without" 'WARN' }
}

Invoke-Step 'ShellCheck for the pre-commit hook' {
    if ($SkipShellCheck) { Write-Log 'Skipped (-SkipShellCheck)'; return }
    Install-Tool 'ShellCheck' 'shellcheck.exe' 'koalaman.shellcheck' 'the pre-commit hook will skip ShellCheck'
}

# --- 4. line endings

# Repos under $Root, not looking inside a repo once found
function Find-Repos([string]$Root, [int]$Depth) {
    $skip = 'AppData', 'node_modules', '.cache', 'scoop', 'OneDrive'
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue(@($Root, 0))
    while ($queue.Count) {
        $dir, $level = $queue.Dequeue()
        if (Test-Path -LiteralPath (Join-Path $dir '.git')) { $dir; continue }
        if ($level -ge $Depth) { continue }
        Get-ChildItem -LiteralPath $dir -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $skip -notcontains $_.Name } |
            ForEach-Object { $queue.Enqueue(@($_.FullName, ($level + 1))) }
    }
}

Invoke-Step 'git: CRLF working trees under your home folder' {
    $found = 0; $scanned = 0
    foreach ($repo in Find-Repos $UserHome 4) {
        $scanned++
        $local = (Invoke-Program $Git @('-C', $repo, 'config', '--local', '--get', 'core.autocrlf')) -join ''
        if ($local -eq 'true') { Write-Log "$repo sets core.autocrlf = true in its own .git/config" 'WARN' }
        # Files that are LF in the repo but CRLF on disk, and not CRLF on purpose
        $records = (Invoke-Program $Git @('-C', $repo, 'ls-files', '--eol', '-z')) -join "`n" -split "`0"
        $files = @($records | Where-Object { $_ -match '^i/lf\s+w/crlf\s+attr/(.*)\t(.+)$' -and $Matches[1] -notmatch 'eol=crlf' } |
            ForEach-Object { ($_ -split "`t", 2)[1] })
        if (-not $files.Count) { continue }
        $found++
        $dirty = @(Invoke-Program $Git @('-C', $repo, 'status', '--porcelain')).Where({ $_ }).Count
        if (-not $FixLineEndings) {
            Write-Log "$repo has $($files.Count) CRLF file(s) that are LF in the repo (run with -FixLineEndings)" 'WARN'
        } elseif ($dirty) {
            Write-Log "$repo has $($files.Count) CRLF file(s) but uncommitted changes: left alone" 'WARN'
        } elseif (Approve-Change $repo "Check out $($files.Count) file(s) again as LF") {
            # In batches, as arguments: piping to a program adds CRLF in PowerShell 5.1
            for ($i = 0; $i -lt $files.Count; $i += 100) {
                $batch = $files[$i..([Math]::Min($i + 99, $files.Count - 1))]
                $null = Invoke-Program $Git (@('-C', $repo, '-c', 'core.autocrlf=false', '-c', 'core.eol=lf', 'checkout-index', '--force', '--') + $batch)
                if ($LASTEXITCODE) { throw "git checkout-index failed in $repo" }
            }
        }
    }
    if (-not $found) { Write-Log "None of the $scanned repos under your home folder has CRLF files that are LF in the repo" }
}

# --- 5. gpg

Invoke-Step 'gpg: YubiKey stub and trust' {
    $null = Invoke-Program $GpgExe @('--batch', '--list-secret-keys', $KeyFpr)
    if ($LASTEXITCODE -eq 0) { Write-Log "Key $KeyFpr (card stub) is already imported" }
    elseif (Approve-Change $KeyFpr 'Import gpg/yubikey_stub.key') {
        $out = Invoke-Program $GpgExe @('--batch', '--import', (Join-Path $Repo 'gpg\yubikey_stub.key'))
        if ($LASTEXITCODE) { throw "gpg --import failed: $($out -join '; ')" }
    }
    $trust = @(Invoke-Program $GpgExe @('--batch', '--export-ownertrust'))
    if ($trust -contains "${KeyFpr}:6:") { Write-Log 'Key is already trusted ultimately' }
    elseif (Approve-Change $KeyFpr 'Set ownertrust to ultimate (6)') {
        $tmp = [IO.Path]::GetTempFileName()
        try {
            Write-TextFile $tmp "${KeyFpr}:6:`n"
            $out = Invoke-Program $GpgExe @('--batch', '--import-ownertrust', $tmp)
            if ($LASTEXITCODE) { throw "gpg --import-ownertrust failed: $($out -join '; ')" }
        } finally { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
    }
}

Invoke-Step 'gpg: gpg-agent serves ssh' {
    $homedir = (Invoke-Program $GpgconfExe @('--list-dirs', 'homedir')) -join ''
    $homedir = [Uri]::UnescapeDataString($homedir)
    $conf = Join-Path $homedir 'gpg-agent.conf'
    $text = if (Test-Path -LiteralPath $conf) { [IO.File]::ReadAllText($conf) } else { '' }
    $restart = $false
    if ($text -match '(?m)^\s*enable-win32-openssh-support\s*$') {
        Write-Log "$conf already has enable-win32-openssh-support"
    } elseif (Approve-Change $conf 'Add enable-win32-openssh-support') {
        if (-not (Test-Path -LiteralPath $homedir)) { New-Item -ItemType Directory -Path $homedir | Out-Null }
        Backup-File $conf
        $nl = if ($text -match "`r`n") { "`r`n" } else { "`n" }
        if ($text -and -not $text.EndsWith("`n")) { $text += $nl }
        Write-TextFile $conf ($text + "enable-win32-openssh-support$nl")
        $restart = $true
    }
    if ($restart) { $null = Invoke-Program $GpgconfExe @('--kill', 'gpg-agent') }
    if (-not $WhatIfPreference) {
        $null = Invoke-Program $GpgconfExe @('--launch', 'gpg-agent')
        if ($LASTEXITCODE) { Write-Log 'gpgconf --launch gpg-agent failed' 'WARN' }
    }
}

Invoke-Step 'gpg: card' {
    $out = @(Invoke-Program $GpgExe @('--batch', '--card-status'))
    if ($LASTEXITCODE) { Write-Log 'No YubiKey found (gpg --card-status failed): plug it in and run again to check' 'WARN'; return }
    # Lines look like "Signature key ....: B2F2 233E ..."
    $serial = (@($out -match '^Serial number') -join '') -replace '^[^:]*:\s*', ''
    $sig = (@($out -match '^Signature key') -join '') -replace '^[^:]*:\s*', ''
    Write-Log "YubiKey serial $serial, signature key $sig"
    if (($sig -replace '\s', '') -ne $KeyFpr) { Write-Log "The card's signature key is not $KeyFpr" 'WARN' }
}

# --- 6. start gpg-agent at sign-in

Invoke-Step 'gpg-agent at sign-in' {
    $startup = [Environment]::GetFolderPath('Startup')
    $shell = New-Object -ComObject WScript.Shell
    $existing = Get-ChildItem -LiteralPath $startup -Filter '*.lnk' -ErrorAction SilentlyContinue |
        Where-Object { $shell.CreateShortcut($_.FullName).TargetPath -like '*\gpg-connect-agent.exe' } |
        Select-Object -First 1
    if ($existing) { Write-Log "Startup shortcut already there: $($existing.FullName)"; return }
    $lnkPath = Join-Path $startup 'gpg-connect-agent.lnk'
    if (Approve-Change $lnkPath "Create shortcut: `"$GpgConnectExe`" /bye") {
        $lnk = $shell.CreateShortcut($lnkPath)
        $lnk.TargetPath = $GpgConnectExe
        $lnk.Arguments = '/bye'
        $lnk.WorkingDirectory = $GnuPGBin
        $lnk.WindowStyle = 7   # minimised
        $lnk.Description = 'Start gpg-agent (YubiKey for git and ssh); from the dotfiles install.ps1'
        $lnk.Save()
    }
}

# --- 7. Windows ssh-agent service

Invoke-Step 'ssh-agent service and the agent pipe' {
    $svc = Get-Service ssh-agent -ErrorAction SilentlyContinue
    if (-not $svc) { Write-Log 'No ssh-agent service' }
    elseif ($svc.Status -eq 'Stopped' -and $svc.StartType -eq 'Disabled') { Write-Log 'ssh-agent service is stopped and disabled' }
    else {
        Write-Log ("ssh-agent service is $($svc.Status)/$($svc.StartType) and would hold the pipe gpg-agent needs. " +
            'In an administrator PowerShell: Stop-Service ssh-agent; Set-Service ssh-agent -StartupType Disabled') 'WARN'
    }
    if ($WhatIfPreference) { return }
    $keys = @(Invoke-Program $SshAddExe @('-L'))
    if ($LASTEXITCODE -eq 0 -and ($keys -match 'cardno:')) {
        Write-Log "ssh sees the YubiKey through gpg-agent: $((@($keys -match 'cardno:'))[0] -replace '^(\S+ \S{16})\S*', '$1...')"
    } else {
        Write-Log "ssh-add -L shows no YubiKey key ($($keys -join '; ')); is the YubiKey in?" 'WARN'
    }
}

# --- 8. yk-touch-notifier-windows

Invoke-Step $YkProduct {
    if ($SkipYkTouchNotifier) { Write-Log 'Skipped (-SkipYkTouchNotifier)'; return }
    if ((Test-Path (Join-Path $YkDir 'yktn-relay.exe')) -and (Test-Path (Join-Path $YkDir 'yktn-notifier.exe'))) {
        Write-Log "Already installed in $YkDir (it updates itself)"
        return
    }
    if (-not (Approve-Change $YkProduct 'Download the latest release from GitHub and install it')) { return }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $api = "https://api.github.com/repos/VibroAxe/$YkProduct/releases/latest"
    $release = Invoke-RestMethod -Uri $api -Headers @{ 'User-Agent' = 'dotfiles-install' }
    $zip = @($release.assets | Where-Object { $_.name -like "$YkProduct-*.zip" }) | Select-Object -First 1
    if (-not $zip) { throw "Release $($release.tag_name) has no $YkProduct-*.zip" }
    $work = Join-Path $env:TEMP "$YkProduct-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        $zipPath = Join-Path $work $zip.name
        Invoke-WebRequest -Uri $zip.browser_download_url -OutFile $zipPath -UseBasicParsing
        $sums = @($release.assets | Where-Object { $_.name -match 'sha256|SHA256SUMS' }) | Select-Object -First 1
        if ($sums) {
            $sumText = (Invoke-WebRequest -Uri $sums.browser_download_url -UseBasicParsing).Content
            if ($sumText -is [byte[]]) { $sumText = [Text.Encoding]::UTF8.GetString($sumText) }
            $hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
            if ($sumText -notmatch "(?i)\b$hash\b") { throw "SHA-256 of $($zip.name) does not match $($sums.name)" }
            Write-Log "SHA-256 matches $($sums.name)"
        } else {
            Write-Log "Release $($release.tag_name) publishes no SHA-256; installing without checking it" 'WARN'
        }
        $unpacked = Join-Path $work 'release'
        Expand-Archive -LiteralPath $zipPath -DestinationPath $unpacked
        $installer = Get-ChildItem -LiteralPath $unpacked -Recurse -Filter 'install.ps1' | Select-Object -First 1
        if (-not $installer) { throw "No install.ps1 in $($zip.name)" }
        $out = Invoke-Program powershell.exe @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
            '-File', $installer.FullName, '-Yes')
        $out | ForEach-Object { Write-Log "  $_" }
        if ($LASTEXITCODE) { throw "its install.ps1 exited with $LASTEXITCODE" }
        Write-Log "Installed $YkProduct $($release.tag_name)"
    } finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}

# --- 9. updates

Invoke-Step 'Updates: fetch over HTTPS, push over ssh' {
    # As newmachine.sh does on Linux: fetching (hourly, unattended) then
    # needs no YubiKey PIN or touch. Updates are trusted by their signatures.
    $https = 'https://github.com/VibroAxe/dotfiles.git'
    $ssh = 'git@github.com:VibroAxe/dotfiles.git'
    $fetchUrl = (Invoke-Program $Git @('-C', $Repo, 'remote', 'get-url', 'origin')) -join ''
    $pushUrl = (Invoke-Program $Git @('-C', $Repo, 'remote', 'get-url', '--push', 'origin')) -join ''
    if ($fetchUrl -eq $https -and $pushUrl -eq $ssh) { Write-Log "origin already fetches from $https and pushes to $ssh"; return }
    if ($fetchUrl -ne $https -and $fetchUrl -ne $ssh) {
        Write-Log "origin is $fetchUrl, not this repo on GitHub: leaving it" 'WARN'
        return
    }
    if (Approve-Change $Repo "origin: fetch from $https, push to $ssh (was fetch $fetchUrl, push $pushUrl)") {
        $null = Invoke-Program $Git @('-C', $Repo, 'remote', 'set-url', '--push', 'origin', $ssh)
        if ($LASTEXITCODE) { throw 'git remote set-url --push failed' }
        $null = Invoke-Program $Git @('-C', $Repo, 'remote', 'set-url', 'origin', $https)
        if ($LASTEXITCODE) { throw 'git remote set-url failed' }
    }
}

Invoke-Step 'Updates: scheduled task' {
    $name = 'dotfiles update'
    $updater = Join-Path $Repo 'updatedots.ps1'
    # conhost --headless: no console window, not even a flash
    $exe = Join-Path $env:SystemRoot 'System32\conhost.exe'
    $taskArgs = "--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$updater`""
    # Change the version when the task's definition changes, so that it is updated
    $description = 'Checks GitHub for dotfile updates and installs them (~/.config/updatedots.ps1). ' +
        'Created by install.ps1 (task v2).'
    $existing = Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue
    if ($existing) {
        $action = @($existing.Actions)[0]
        if ($action.Execute -eq $exe -and $action.Arguments -eq $taskArgs -and $existing.Description -eq $description) {
            Write-Log "Scheduled task '$name' is already set up ($($existing.State))"
            return
        }
    }
    $verb = if ($existing) { 'Update' } else { 'Create' }
    if (-not (Approve-Change "\$name" "$verb scheduled task: runs updatedots.ps1 with no window at sign-in and hourly")) { return }
    if ($existing) {
        New-Item -ItemType Directory -Force -Path $AclBackupDir | Out-Null
        $xmlBackup = Join-Path $AclBackupDir "$name.$Stamp.xml"
        Export-ScheduledTask -TaskName $name -TaskPath '\' | Set-Content -LiteralPath $xmlBackup -Encoding UTF8
        Write-Log "Saved the old task to $xmlBackup"
    }
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $action = New-ScheduledTaskAction -Execute $exe -Argument $taskArgs -WorkingDirectory $Repo
    # At sign-in, and hourly from now on (only while you're signed in)
    $atLogOn = New-ScheduledTaskTrigger -AtLogOn -User $user
    $atLogOn.Delay = 'PT2M'
    $hourly = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Hours 1)
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 1)
    # Runs as you, only while you're signed in, so its dialog can reach you
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $name -TaskPath '\' -Action $action -Trigger $atLogOn, $hourly -Settings $settings `
        -Principal $principal -Description $description -Force | Out-Null
}

# --- 10. Claude Code

Invoke-Step 'jq for the Claude Code status line' {
    if ($SkipJq) { Write-Log 'Skipped (-SkipJq)'; return }
    Install-Tool 'jq' 'jq.exe' 'jqlang.jq' 'the Claude Code status line will show n/a'
}

# Makes $Link (~/.claude) a junction to $Target (claude/ in this repo), as
# installdots.sh does with a symlink; a junction needs no admin rights. A real
# ~/.claude is merged in first: everything in it is copied to $Target unless
# $Target already has that file (so the repo's tracked config wins), every
# file is checked to be there, and only then is the original renamed to
# <Link>.pre-dotfiles.<timestamp>. claude/.gitignore keeps the credentials,
# history and transcripts this brings in out of the repo.
function Move-ClaudeHome([string]$Link, [string]$Target) {
    $Target = (Resolve-Path -LiteralPath $Target).Path.TrimEnd('\')
    $item = Get-Item -LiteralPath $Link -Force -ErrorAction SilentlyContinue
    if ($item -and $item.LinkType) {
        $dest = "$(@($item.Target)[0])".TrimEnd('\')
        if ($dest -eq $Target) { Write-Log "$Link already points to $Target"; return }
        Write-Log "$Link is a $($item.LinkType) to $dest, not ${Target}: leaving it" 'WARN'
        return
    }
    if ($item -and -not $item.PSIsContainer) { throw "$Link is a file: move it out of the way and run again" }
    if ($item) {
        # Claude Code and the Claude app write to ~/.claude all the time
        $running = @(Get-Process -Name claude -ErrorAction SilentlyContinue)
        if ($running.Count) {
            Write-Log ("Claude is running ($($running.Count) process(es)) and writes to ${Link}: not moving it. " +
                'Quit the Claude app (including from the system tray) and any Claude Code sessions, ' +
                'then run install.ps1 again from a PowerShell window.') 'WARN'
            return
        }
        $backup = "$Link.pre-dotfiles.$Stamp"
        if (-not (Approve-Change $Link "Merge into $Target, keep the original as $backup, then link it")) { return }
        # /XC /XN /XO: copy only what $Target doesn't have; /XJ: not through links
        $out = @(Invoke-Program robocopy.exe @($Link, $Target, '/E', '/XC', '/XN', '/XO', '/XJ',
            '/COPY:DAT', '/DCOPY:DAT', '/R:1', '/W:1', '/NP', '/NFL', '/NDL', '/NJH', '/NJS'))
        if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE): $($out -join '; ')" }
        $missing = New-Object Collections.Generic.List[string]
        $files = @(Get-ChildItem -LiteralPath $Link -Recurse -Force -File)
        foreach ($f in $files) {
            $rel = $f.FullName.Substring($Link.Length).TrimStart('\')
            $copy = Join-Path $Target $rel
            if (-not (Test-Path -LiteralPath $copy)) { $missing.Add($rel) }
            elseif ((Get-FileHash -LiteralPath $f.FullName).Hash -ne (Get-FileHash -LiteralPath $copy).Hash) {
                Write-Log "$rel differs: kept the repo's copy (yours stays in $backup)" 'WARN'
            }
        }
        if ($missing.Count) { throw "$($missing.Count) file(s) not copied ($($missing -join ', ')): $Link left as it was" }
        Write-Log "All $($files.Count) file(s) from $Link are in $Target"
        Rename-Item -LiteralPath $Link -NewName (Split-Path -Leaf $backup)
        Write-Log "Kept the original as $backup"
    } elseif (-not (Approve-Change $Link "Link to $Target")) { return }
    New-Item -ItemType Junction -Path $Link -Target $Target | Out-Null
    Write-Log "$Link now points to $Target"
}

Invoke-Step 'Claude Code: ~/.claude' {
    Move-ClaudeHome (Join-Path $UserHome '.claude') (Join-Path $Repo 'claude')
}

# --- done

Write-Log ("=== Done: {0} change(s), {1} warning(s), {2} failed step(s)" -f $script:Changes, $script:Warnings, $script:Failures)
if ($script:Failures) { exit 1 }
