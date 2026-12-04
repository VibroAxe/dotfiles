#!/bin/bash

if [ "$BASH_VERSION" = '' ]; then
	#This file doesn't work with dash, make sure we are running in bash as per the shebang
	exec bash "$0" "$@"
fi

# Only Debian/Ubuntu (and derivatives) are supported
if [ -f /etc/os-release ]; then
    . /etc/os-release
    OS=$NAME
    VER=$VERSION_ID
    OS_ID=$ID              # e.g. ubuntu, debian
    OS_ID_LIKE=$ID_LIKE    # e.g. "ubuntu debian" on Mint/Pop!_OS
else
    OS=$(uname -s)
    VER=$(uname -r)
fi

# Ubuntu or an Ubuntu derivative (PPAs only work on these)
IS_UBUNTU=false
if [[ "$OS_ID" == "ubuntu" || " $OS_ID_LIKE " == *" ubuntu "* ]]; then
	IS_UBUNTU=true
fi

echo "Detected OS: $OS @ $VER"

# If we aren't checked out to ~/.config then create some links
if [[ ! "$(dirname $(readlink -f $0))" == "$(readlink -f ~/.config)"* ]]; then
	confmove=0
	confbak=~/.config.pre-dotfiles.$(date +%Y%m%d%H%M%S)
	if [ -d ~/.config ]; then
		echo "Backing up existing .config to $confbak"
		confmove=1
		mv ~/.config "$confbak"
	fi
	ln -s "$(dirname "$(readlink -f "$0")")" ~/.config
	if (( confmove )); then
		echo "Importing legacy .config"
		# Never overwrite repo files; anything that clashes stays in the backup
		shopt -s dotglob nullglob
		for f in "$confbak"/*; do
			[ -e ~/.config/"$(basename "$f")" ] || mv "$f" ~/.config/
		done
		shopt -u dotglob nullglob
		rmdir "$confbak" 2>/dev/null || echo "Some of the old .config clashed with the repo; left in $confbak"
	fi
fi

# Debian/Ubuntu packages (tmuxp is packaged on both)
sudo apt update
sudo apt-get install -y sudo vim python3-pip jq tmux tmuxp

if grep -qE "(microsoft)" /proc/version &> /dev/null ; then
	OS=WSL
	VER=2
	#WSL2, get pageant
	mkdir -p ~/.ssh
	if $IS_UBUNTU; then
		# Ubuntu on WSL: use the wslutilities PPA for the latest wslu
		sudo add-apt-repository -y ppa:wslutilities/wslu
		sudo apt-get update
	fi
	sudo apt-get install -y socat wslu vim-gtk3
	WINHOME=$(wslpath "$(wslvar USERPROFILE)")
	mkdir -p "$WINHOME/bin"
	wget https://github.com/BlackReloaded/wsl2-ssh-pageant/releases/download/v1.2.0/wsl2-ssh-pageant.exe -O "$WINHOME/bin/wsl2-ssh-pageant.exe"
	chmod +x "$WINHOME/bin/wsl2-ssh-pageant.exe"
	ln -sf "$WINHOME/bin/wsl2-ssh-pageant.exe" ~/.ssh/
	# Prefer Windows gpg.exe (YubiKey) over WSL's gpg when both exist.
	# Aliases aren't expanded in scripts, so use a variable here;
	# bashrc.d/03-gpg.sh sets the alias for interactive shells.
	command -v gpg.exe >/dev/null && GPG=gpg.exe
	git config --global gpg.program gpg.exe
fi

#liquid prompt
which acpi
if [ $? -eq 1 ]; then
	if [[ "$CODESPACES" != "true" ]]; then 
		read -p "Couldn't find acpi command, install? [Yn]" choice
		choice=${choice:-y}
		choice=`echo "$choice" | tr '[:upper:]' '[:lower:]'`
		if [[ $choice == "y" ]]; then
			sudo apt install acpi -y
		fi
  	fi
fi

#Setup git
if [[ "$USER" != "codespace" ]]; then
	git config --global user.name "VibroAxe"
	git config --global user.email "vibs@macrolevel.co.uk"
	git config --global user.signingkey 870B0F17FCC20B51013482AD40B6BA8C883A7FF2
fi
git config --global pull.rebase true # Force existing branches to use rebase.
git config --global push.default current
# Force gpg signing, can be overridden with gpg commit --no-gpg-sign
git config --global commit.gpgsign true

"${GPG:-gpg}" --import < ~/.config/gpg/yubikey_stub.key
# My own hardware (YubiKey) key: ultimately trusted on my machines, so git
# reports my signed commits as fully valid (updatedots.sh also pins its fingerprint)
echo "870B0F17FCC20B51013482AD40B6BA8C883A7FF2:6:" | "${GPG:-gpg}" --import-ownertrust

#Clone scripts and install
git clone https://github.com/VibroAxe/scripts.git ~/scripts
pushd ~/scripts
git remote set-url origin --push git@github.com:VibroAxe/scripts.git
popd

#Finally install and link the dotfiles 
echo Installing Dots
~/.config/installdots.sh
echo Done Installing Dots
echo Install complete
