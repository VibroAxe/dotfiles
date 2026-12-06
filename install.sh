#!/bin/bash

if [ "$BASH_VERSION" = '' ]; then
	#This file doesn't work with dash, make sure we are running in bash as per the shebang
	exec bash "$0" "$@"
fi

# Only Debian/Ubuntu (and derivatives) are supported
if [ -f /etc/os-release ]; then
    # shellcheck source=/dev/null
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
if [[ ! "$(dirname "$(readlink -f "$0")")" == "$(readlink -f ~/.config)"* ]]; then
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
	# wsl2-ssh-pageant relays the WSL agent socket to Windows Pageant (YubiKey).
	# Pinned by SHA-256: the project is archived, so v1.2.0 is final and any
	# other content means a corrupted or tampered download.
	PAGEANT_URL=https://github.com/BlackReloaded/wsl2-ssh-pageant/releases/download/v1.2.0/wsl2-ssh-pageant.exe
	PAGEANT_SHA256=fe2294b050b70454bb038ec7b94a8357c45f8d3d4c505a4f374e4a495bfcaf27
	PAGEANT_EXE="$WINHOME/bin/wsl2-ssh-pageant.exe"
	if echo "$PAGEANT_SHA256  $PAGEANT_EXE" | sha256sum -c --status 2>/dev/null; then
		echo "wsl2-ssh-pageant already installed and verified"
	else
		[ -e "$PAGEANT_EXE" ] && echo >&2 "Existing $PAGEANT_EXE doesn't match the pinned checksum; replacing it"
		pageant_tmp=$(mktemp)
		if wget -q "$PAGEANT_URL" -O "$pageant_tmp" &&
			echo "$PAGEANT_SHA256  $pageant_tmp" | sha256sum -c --status; then
			mv "$pageant_tmp" "$PAGEANT_EXE"
			chmod +x "$PAGEANT_EXE"
			echo "wsl2-ssh-pageant installed and verified"
		else
			rm -f "$pageant_tmp"
			echo >&2 "ERROR: wsl2-ssh-pageant download failed or didn't match the pinned checksum; not installed"
		fi
	fi
	ln -sf "$PAGEANT_EXE" ~/.ssh/
	# Prefer Windows gpg.exe (YubiKey) over WSL's gpg when both exist.
	# Aliases aren't expanded in scripts, so use a variable here;
	# bashrc.d/03-gpg.sh sets the alias for interactive shells.
	command -v gpg.exe >/dev/null && GPG=gpg.exe
	git config --global gpg.program gpg.exe
fi

#liquid prompt (battery display)
if ! command -v acpi >/dev/null && [[ "$CODESPACES" != "true" ]]; then
	read -r -p "Couldn't find acpi command, install? [Yn] " choice
	if [[ "${choice:-y}" =~ ^[Yy] ]]; then
		sudo apt-get install -y acpi
	fi
fi

#Git settings and identity live in ~/.config/git (set up by installdots.sh)

"${GPG:-gpg}" --import < ~/.config/gpg/yubikey_stub.key
# My own hardware (YubiKey) key: ultimately trusted on my machines, so git
# reports my signed commits as fully valid (updatedots.sh also pins its fingerprint)
echo "B2F2233ED69E7BF1D0457933C30C3D97C4471A2F:6:" | "${GPG:-gpg}" --import-ownertrust

#Clone scripts and install
git clone https://github.com/VibroAxe/scripts.git ~/scripts
git -C ~/scripts remote set-url origin --push git@github.com:VibroAxe/scripts.git

#Finally install and link the dotfiles 
echo Installing Dots
~/.config/installdots.sh
echo Done Installing Dots
echo Install complete
