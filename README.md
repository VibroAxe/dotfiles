# dotfiles - The GIT repo for all my dotfiles
My .Config folder

## Steps to fun

* git clone git@github.com:VibroAxe/dotfiles.git ~/.config
* ~/.config/newmachine.sh

## Windows
Windows uses only the ssh, git and gpg config, from a second clone:

* `git clone git@github.com:VibroAxe/dotfiles.git %USERPROFILE%\.config`
* A PowerShell installer (`install.ps1`) will follow to link it into place.
* `ssh/config.windows` is the Windows ssh entry point: `ssh/config` minus the POSIX-only `ssh/config.posix`, plus `ssh/config.windows-only` (event.liab bare names forward the agent, `User vibs`).
* `git/config.windows` holds the Windows-only git settings.
* `.gitattributes` keeps every file LF (`*.ps1` CRLF), whatever `core.autocrlf` is set to.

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
`~/.claude` (Claude Code) is linked to `~/.config/claude` by `installdots.sh`. An existing `~/.claude` is merged in and backed up to `~/.claude.pre-dotfiles.<timestamp>`.
`claude/.gitignore` is an allowlist: only `settings.json`, `CLAUDE.md`, `keybindings.json`, `agents/`, `commands/`, `hooks/`, `output-styles/` and `skills/` are tracked. Credentials, history and transcripts stay local. Use `git add -f` in there only if you're sure.

### dotvim
Losely based on initial work from https://github.com/leepa/dotvim

