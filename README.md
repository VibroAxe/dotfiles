# dotfiles - The GIT repo for all my dotfiles
My .Config folder

## Steps to fun

* git clone git@github.com:VibroAxe/dotfiles.git ~/.config
* ~/.config/newmachine.sh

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

