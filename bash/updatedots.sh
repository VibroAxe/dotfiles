#!/bin/bash

####################################################
#update the .config repo before doing anything else#
####################################################

# --resume: re-check and ask without a timeout (run via `dots-update`)
DOTS_RESUME=0
[ "$1" = "--resume" ] && DOTS_RESUME=1

pushd ~/.config > /dev/null

#Inform the user of any unstaged/published changes
err=0
git update-index -q --ignore-submodules --refresh
git rev-parse --verify HEAD >/dev/null || exit 1

if ! git diff-files --quiet --ignore-submodules
    then
        echo >&2 "You have unstaged changes in ~/.config"
        err=1
    fi

if ! git diff-index --cached --quiet --ignore-submodules HEAD --
    then
        if [ $err = 0 ]
        then
            echo >&2 "Your have uncommitted changes in ~/.config"
        else
            echo >&2 "Additionally, your index contains uncommitted changes"
        fi
        err=1
    fi

if [ $(git rev-list HEAD@{upstream}..HEAD | wc -l) != "0" ]
	then
        if [ $err = 0 ]
        then
            echo >&2 "Your have unpublished changes in ~/.config"
        else
            echo >&2 "Additionally, your index contains unpublished changes"
        fi
        err=1
    fi

if [ $err -ne 0 ]
	then
		echo 
	fi

# Commits signed by this key (my YubiKey) are installed automatically.
# Anything else (GitHub web editor, Codespaces, unsigned) must be confirmed:
# the prompt defaults to NO after a short timeout (and immediately with no
# terminal), so unattended sessions skip it; `dots-update` resumes later.
# Bad (tampered) signatures are always refused.
DOTS_SIGNING_KEY=870B0F17FCC20B51013482AD40B6BA8C883A7FF2
DOTS_CONFIRM_TIMEOUT=${DOTS_CONFIRM_TIMEOUT:-5}

# Print "STATUS<TAB>description" for each commit in $1 not signed by my key
untrusted_commits() {
	local st fp rest why
	while IFS='|' read -r st fp rest; do
		fp=${fp//$'\r'/}   # Windows gpg.exe (WSL) adds a CR to the fingerprint
		# G = good+trusted, U = good but trust not set on this machine;
		# either is fine because the primary key fingerprint is pinned
		[[ ( "$st" == G || "$st" == U ) && "$fp" == "$DOTS_SIGNING_KEY" ]] && continue
		case "$st" in
			N) why="unsigned" ;;
			G|U) why="signed by another key" ;;
			E) why="signed by an unknown key (e.g. GitHub web editor)" ;;
			X|Y) why="signed with an expired key" ;;
			R) why="signed with a revoked key" ;;
			B) why="BAD SIGNATURE" ;;
			*) why="signature status $st" ;;
		esac
		printf '%s\t%s [%s]\n' "$st" "$rest" "$why"
	done < <(git log --format='%G?|%GP|%h %an: %s' "$1")
}

# Ask whether to install untrusted commits in range $1; returns 0 to install.
# Defaults to no. Times out unless resuming; viewing the diff drops the timeout.
confirm_untrusted() {
	local ans prompt timeout_opt=()
	if [ ! -t 0 ]; then
		echo "No terminal to ask, not installing"
		return 1
	fi
	if (( DOTS_RESUME == 0 )); then
		timeout_opt=(-t "$DOTS_CONFIRM_TIMEOUT")
	fi
	while true; do
		prompt="Install them? [y/N/d=show diff] "
		(( ${#timeout_opt[@]} )) && prompt+="(auto-no in ${DOTS_CONFIRM_TIMEOUT}s) "
		if ! read "${timeout_opt[@]}" -r -p "$prompt" ans; then
			echo
			echo "No answer, not installing"
			return 1
		fi
		case "$ans" in
			[Yy]*) return 0 ;;
			[Dd]*) git log -p --stat "$1"; timeout_opt=() ;;
			*) return 1 ;;
		esac
	done
}

if ([ "$USER" = "codespace" ] || timeout 1 ping -q -w1 -c1 google.com &>/dev/null); then
	upstream=""
	if ! git fetch -q 2>/dev/null; then
		echo >&2 "Couldn't fetch dotfiles from github"
	elif ! upstream=$(git rev-parse -q --verify '@{upstream}'); then
		echo >&2 "~/.config has no upstream branch, not updating"
		upstream=""
	fi
	if [ -n "$upstream" ]; then
		install=1
		if [ "$(git rev-list --count HEAD.."$upstream")" -eq 0 ]; then
			echo "No update to dotfiles"
			install=0
		else
			untrusted=$(untrusted_commits HEAD.."$upstream")
			if [ -n "$untrusted" ]; then
				echo "Dotfile update contains commits not signed by your key:"
				cut -f2- <<< "$untrusted" | sed 's/^/  /'
				if cut -f1 <<< "$untrusted" | grep -qx B; then
					echo >&2 "Refusing to install: a commit has a BAD signature. Investigate ~/.config before pulling."
					install=0
				elif ! confirm_untrusted HEAD.."$upstream"; then
					echo "Dotfile update NOT installed. Run 'dots-update' to review and install it."
					install=0
				fi
			fi
		fi
		# Merge exactly the commit that was checked, not whatever is upstream now
		if [ $install -eq 1 ]; then
			if git merge --ff-only -q "$upstream"; then
				echo "Dotfiles have been updated, reinstalling dots"
				~/.config/installdots.sh
				echo "Updated and installed dotfiles"
				echo "If prerequesites have changed, you may need to run ~/.config/install.sh"
			else
				echo >&2 "Couldn't fast-forward ~/.config (local changes or diverged), not updating"
			fi
		fi
	fi
else
	echo -e >&2 "No network, couldn't update dotfiles from github\n"
fi

popd > /dev/null
