#!/bin/bash

function git_clone_or_pull() {
	repo=$1
	targetdir=$2
	if [ $# -lt 1 ]; then
		echo ERROR: No Repo provided
		return 1
	fi
	if [ $# -lt 2 ]; then
		targetdir=$(basename "$repo")
		targetdir=${targetdir%.git}
	fi
	if [ -d "$targetdir" ]; then
		echo "Updating $targetdir"
		git -C "$targetdir" pull
	else
		echo "Cloning $repo into $targetdir"
		git clone "$repo" "$targetdir"
	fi
}

# Point $2 at $1. Never prompts and never deletes: anything already at $2
# that isn't a symlink is moved aside to $2.bak.<timestamp>. Safe for
# unattended runs (codespaces, auto-update from updatedots.sh).
function update_link() {
	local s=$1 t=$2
	if [ -L "$t" ]; then
		# Already correct: nothing to do
		[ "$(readlink "$t")" = "$s" ] && return
		unlink "$t"
	elif [ -e "$t" ]; then
		local bak
		bak="$t.bak.$(date +%Y%m%d%H%M%S)"
		echo "$t already exists, backing up to $bak"
		mv "$t" "$bak"
	fi
	mkdir -p "$(dirname "$t")"
	ln -s "$s" "$t"
}

cd ~ || exit 1

# Fix any regressions
[[ -f ~/.config/bash/bashrc.d/local ]] && echo "Moving bashrc.d/local to new home" && mv ~/.config/bash/bashrc.d/local ~/.config/bash/local

#Bash files
update_link ~/.config/bash/profile ~/.profile
update_link ~/.config/bash/dir_colors ~/.dir_colors
update_link ~/.config/bash/bashrc ~/.bashrc


git_clone_or_pull https://github.com/liquidprompt/liquidprompt.git ~/.config/liquidprompt/liquidprompt

#Dotvim
update_link ~/.config/vim ~/.vim
update_link ~/.config/vim/vimrc ~/.vimrc
# Migrate from Vundle to vim-plug: keep the old plugin folder as a backup
if [ -d ~/.config/vim/bundle ]; then
	vimbak=~/.config/vim/bundle.vundle-backup.$(date +%Y%m%d%H%M%S)
	echo "Moving old Vundle plugins to $vimbak (safe to delete)"
	mv ~/.config/vim/bundle "$vimbak"
fi
# Install/clean plugins headlessly in the background so a dotfile update at
# login isn't held up by git clones (vimrc fetches vim-plug itself if needed)
if command -v vim >/dev/null; then
	mkdir -p ~/.cache/dotfiles
	(setsid nohup vim -Es -i NONE -u ~/.vimrc +'PlugClean!' +'PlugInstall --sync' +qa \
		</dev/null >~/.cache/dotfiles/vim-plug.log 2>&1 &)
fi

#Tmux
update_link ~/.config/tmuxp ~/.tmuxp
update_link ~/.config/tmux/tmux.conf ~/.tmux.conf
#tmux.conf and tmuxr use TERM=tmux-256color; older/minimal systems lack the
#terminfo, so compile it into ~/.terminfo (no sudo, safe unattended)
if ! infocmp tmux-256color >/dev/null 2>&1; then
	echo "Installing tmux-256color terminfo into ~/.terminfo"
	tic -x -o ~/.terminfo ~/.config/tmux/tmux-256color.terminfo
fi

#Claude Code
#If Claude Code already created a real ~/.claude (e.g. a new machine), merge its
#contents in without overwriting tracked config, and keep the original as a backup
#rather than letting update_link delete it (it holds credentials and history)
mkdir -p ~/.config/claude
if [ -d ~/.claude ] && [ ! -L ~/.claude ]; then
	claude_backup=~/.claude.pre-dotfiles.$(date +%Y%m%d%H%M%S)
	echo "Migrating existing ~/.claude into ~/.config/claude (original kept at $claude_backup)"
	cp -a -n ~/.claude/. ~/.config/claude/ 2>/dev/null || true
	mv ~/.claude "$claude_backup"
fi
update_link ~/.config/claude ~/.claude

#Git
#Shared settings are in ~/.config/git/config, which git reads automatically.
#Identity (and the work email rules), then the Linux-only settings, are
#included from the TOP of ~/.gitconfig, so anything set later in ~/.gitconfig
#still overrides them on a given machine.
#Skipped in Codespaces, where GitHub provides the identity.
if [[ "$USER" != "codespace" ]]; then
	touch ~/.gitconfig
	# shellcheck disable=SC2088 # literal ~: matching the text in ~/.gitconfig
	if ! git config --global --get-all include.path | grep -qxF "~/.config/git/identity"; then
		echo "Including ~/.config/git/identity from ~/.gitconfig"
		{ printf '[include]\n\tpath = ~/.config/git/identity\n'; cat ~/.gitconfig; } > ~/.gitconfig.new
		cat ~/.gitconfig.new > ~/.gitconfig && rm ~/.gitconfig.new
	fi
	#Linux-only git settings (git/config.linux), straight after the identity
	# shellcheck disable=SC2088 # literal ~: matching the text in ~/.gitconfig
	if ! git config --global --get-all include.path | grep -qxF "~/.config/git/config.linux"; then
		echo "Including ~/.config/git/config.linux from ~/.gitconfig"
		awk '{ print } !done && $0 == "\tpath = ~/.config/git/identity" { print "\tpath = ~/.config/git/config.linux"; done = 1 }' \
			~/.gitconfig > ~/.gitconfig.new
		cat ~/.gitconfig.new > ~/.gitconfig && rm ~/.gitconfig.new
		#Identity line not found (edited by hand): add it at the end instead
		if ! git config --global --get-all include.path | grep -qxF "~/.config/git/config.linux"; then
			git config --global --add include.path "~/.config/git/config.linux"
		fi
	fi
	#Remove old copies of the managed values written by earlier install.sh runs.
	#Exact matches only, so deliberate per-machine overrides are kept.
	for kv in user.name=VibroAxe user.email=vibs@macrolevel.co.uk \
		user.signingkey=870B0F17FCC20B51013482AD40B6BA8C883A7FF2 \
		pull.rebase=true push.default=current commit.gpgsign=true; do
		if [ "$(git config --global --get "${kv%%=*}")" = "${kv#*=}" ]; then
			git config --global --unset "${kv%%=*}"
		fi
	done
fi

#Use the repo's tracked hooks (ShellCheck pre-commit)
git -C ~/.config config core.hooksPath .githooks

#ssh
#Check .ssh exists
mkdir -p ~/.ssh
#override ssh config checkout
#(config.posix and config.common are included from config via ~/.config, so
#they need no links of their own)
chmod 600 ~/.config/ssh/config ~/.config/ssh/config.posix ~/.config/ssh/config.common
[ -f ~/.config/ssh/config.local ] && chmod 600 ~/.config/ssh/config.local
chmod 600 ~/.config/ssh/config.d/*
#link files
#mv to socket files if they exist
update_link ~/.config/ssh/config.d ~/.ssh/config.d
update_link ~/.config/ssh/config ~/.ssh/config

