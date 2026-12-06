# dotfiles - The GIT repo for all my dotfiles
My .Config folder

## Steps to fun

* git clone git@github.com:VibroAxe/dotfiles.git ~/.config
* ~/.config/newmachine.sh

## Windows
Windows uses only the ssh, git and gpg config, from a second clone:

```powershell
git clone git@github.com:VibroAxe/dotfiles.git $HOME\.config
powershell -NoProfile -ExecutionPolicy Bypass -File $HOME\.config\install.ps1 -WhatIf   # see what it would do
powershell -NoProfile -ExecutionPolicy Bypass -File $HOME\.config\install.ps1
```

Needs Git for Windows, Windows OpenSSH (`C:\Windows\System32\OpenSSH`) and Gpg4win (64-bit, `C:\Program Files\GnuPG`). `install.ps1` needs no administrator rights or Developer Mode. It never prompts, and running it again changes nothing that is already right. Before changing a file it copies it to `<file>.pre-dotfiles.<timestamp>`, and before changing ACLs it saves them under `%LOCALAPPDATA%\dotfiles-install`. Everything it does is logged to `install.log` (gitignored). It:

* **ssh**: makes `~/.ssh/config` a one-line `Include ~/.config/ssh/config.windows` (Windows can't symlink without admin rights), and gives `~/.ssh` and `~/.config/ssh` owner-only ACLs (you and SYSTEM), because Win32-OpenSSH rejects config files that others can write.
* **git**: includes `git/identity` then `git/config.windows` from the top of `~/.gitconfig`, as `installdots.sh` does with `git/identity` and `git/config.linux` on Linux. Settings in `~/.gitconfig` that only repeat the repo are removed. Overrides for one machine stay below the includes and win. It also sets `core.hooksPath` to `.githooks` for this repo, and installs ShellCheck for your user with winget if it is missing (`-SkipShellCheck` to skip). Open a new terminal afterwards so that git finds it.
* **Line endings**: lists repos under your home folder that have CRLF files that are LF in the repo. `-FixLineEndings` checks those files out again as LF, only in repos with nothing uncommitted.
* **gpg**: imports the YubiKey card stub (`gpg/yubikey_stub.key`), trusts the key ultimately, makes sure `gpg-agent.conf` has `enable-win32-openssh-support` (so the YubiKey serves ssh through the `openssh-ssh-agent` pipe), and checks `gpg --card-status`. A `gpg-connect-agent /bye` shortcut in the Startup folder starts gpg-agent at sign-in.
* **ssh-agent**: checks that the Windows `ssh-agent` service is stopped and disabled, because it would hold the pipe. It only reports this: changing the service needs an administrator PowerShell (`Stop-Service ssh-agent; Set-Service ssh-agent -StartupType Disabled`).
* **yk-touch-notifier-windows**: installs the latest release if it is missing (`-SkipYkTouchNotifier` to skip). It updates itself after that.
* **Updates**: makes this clone fetch over HTTPS and push over ssh, as `newmachine.sh` does on Linux, so the hourly fetch never needs the YubiKey. It also creates a **dotfiles update** scheduled task for your user. The task runs `updatedots.ps1` with no window at sign-in and then hourly.

* **Claude Code**: makes `~/.claude` a directory junction to `claude/`, as `installdots.sh` does with a symlink on Linux. A junction needs no admin rights. An existing `~/.claude` is merged in first: everything in it is copied into `claude/` unless the repo already has that file, so the tracked `settings.json` wins and a clashing file is reported. Every file is checked to be there before the original is renamed to `~/.claude.pre-dotfiles.<timestamp>`. Claude Code writes to `~/.claude` all the time, so this only happens while Claude isn't running. Quit the Claude app, including from the system tray, and any Claude Code sessions, then run `install.ps1` from a PowerShell window. It also installs `jq` with winget if it is missing (`-SkipJq` to skip), because the shared status line needs it.

`updatedots.ps1` is the Windows counterpart of `bash/updatedots.sh`:

* It fetches, and fast-forwards only if every new commit is signed by my key (B2F2…1A2F). It then runs `install.ps1` and shows a notification.
* If any commit isn't signed by my key, a dialog lists those commits, with **Install them**, **Show changes** and **Not now**. The dialog stays on top but never takes keyboard focus, so typing elsewhere can't answer it; only a click can. It says "not now" by itself after 10 minutes, unless you've clicked **Show changes**. It doesn't ask again about the same update.
* A commit with a bad signature is never installed, and you get a notification.
* To look at an update again, or to check straight away, run it in a console. There it asks with no time limit, and `d` shows the diff:

  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File $HOME\.config\updatedots.ps1 -Review
  ```
* It logs to `updatedots.log` (gitignored).

The files:

* `ssh/config.windows` is the Windows ssh entry point: `ssh/config` minus the POSIX-only `ssh/config.posix`, plus `ssh/config.windows-only` (event.liab bare names forward the agent, `User vibs`). Its Includes are absolute, so `~/.ssh` needs nothing else.
* `git/config` holds the shared git settings. Git reads it by itself on both systems, because it is `~/.config/git/config`. `git/config.windows` holds the Windows-only settings, and `git/config.linux` the Linux-only ones (none yet). Each machine's `~/.gitconfig` includes only its own file.
* `git/config.winhome` (from `git/config.windows`) checks out LF in every repo under `%USERPROFILE%`, since WSL usually reaches them through `/mnt/c`. A repo's own `.gitattributes` or `.git/config` still wins.
* `.gitattributes` keeps every file in this repo LF (`*.ps1` CRLF), whatever `core.autocrlf` is set to.
* The pre-commit hook runs ShellCheck on staged shell scripts. If ShellCheck isn't installed, the hook skips it with a warning.

From WSL, repos under `/mnt/c` (Windows-side checkouts) pick up `git/config.mnt-c` through an `includeIf "gitdir:/mnt/c/"` in `git/config`. It turns off `fileMode`, `trustctime` and `autocrlf` and uses `checkStat = minimal`, so WSL git doesn't report every file as modified. A repo's own `.git/config` still overrides it.

## Dependencies
* vim
* tmux(>2.0) / tmux-next 
* bash
* liquidprompt
* vim-plug (vim plugin manager, fetched on first run)
* These dotfiles probably expect to have the scripts repo from VibroAxe/scripts.git installed too!

## Editing
If creating a new dotfile, don't forget to add the ln -s into ~/.config/installdots.sh

## Extra info

### bash
* ssh overridden with function to provide hostname information to tmux if available
* tmux overrride to tmux-next if exists
* tmuxr to ssh remote host and launch remote ssh with delegated control (see tmux)
* liquidprompt

### tmux
Functionality for nested tmuxs (depth of one)
* Shift-up moves into remote session
* Shift-down moves back to local session
* `<prefix>-` Splits pane horiztonally
* `<prefix>|` Splits pane vertically
* `<prefix>D` Duplicates pane into vertical split
* `<prefix>`>`C-d`>`-` Duplicates pane into horizontal split
* `<prefix>`>`C-d`>`|` Duplicates pane into vertical split
* `<prefix>s` Syncronises all panes

### claude
`~/.claude` (Claude Code) is linked to `~/.config/claude` by `installdots.sh` (and by `install.ps1` on Windows, with a junction). An existing `~/.claude` is merged in and backed up to `~/.claude.pre-dotfiles.<timestamp>`.
`claude/.gitignore` is an allowlist: only `settings.json`, `CLAUDE.md`, `keybindings.json`, `agents/`, `commands/`, `hooks/`, `output-styles/` and `skills/` are tracked. Credentials, history and transcripts stay local. Use `git add -f` in there only if you're sure.

### dotvim
Losely based on initial work from https://github.com/leepa/dotvim

