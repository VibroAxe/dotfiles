#!/bin/bash

####################################################
#update the .config repo before doing anything else#
####################################################

# --resume: re-check and ask without a timeout (run via `dots-update`)
DOTS_RESUME=0
[ "$1" = "--resume" ] && DOTS_RESUME=1

pushd ~/.config > /dev/null || exit 1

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

if [ "$(git rev-list '@{upstream}..HEAD' 2>/dev/null | wc -l)" != "0" ]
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
DOTS_SIGNING_KEY=B2F2233ED69E7BF1D0457933C30C3D97C4471A2F
DOTS_CONFIRM_TIMEOUT=${DOTS_CONFIRM_TIMEOUT:-5}

# Only check github at most this often (seconds); after a failed fetch
# (offline, blocked) retry sooner. `dots-update` always checks.
DOTS_CHECK_INTERVAL=${DOTS_CHECK_INTERVAL:-3600}
DOTS_RETRY_INTERVAL=${DOTS_RETRY_INTERVAL:-300}
DOTS_FETCH_TIMEOUT=${DOTS_FETCH_TIMEOUT:-5}
DOTS_STAMP=${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/next-update-check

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

# Is a check due? The stamp holds the epoch time of the next check.
printf -v now '%(%s)T' -1
next_check=0
[ -r "$DOTS_STAMP" ] && read -r next_check < "$DOTS_STAMP"
[[ "$next_check" =~ ^[0-9]+$ ]] || next_check=0

do_check=$DOTS_RESUME
if (( ! do_check && now >= next_check )); then
	# Only one shell checks: shells opened together (e.g. several tmux panes)
	# that can't get the lock skip straight away. The lock is held until exit.
	[ -d "${DOTS_STAMP%/*}" ] || mkdir -p "${DOTS_STAMP%/*}"
	exec 9>> "$DOTS_STAMP.lock"
	if flock -n 9; then
		# Re-read: another shell may have just finished a check
		next_check=0
		[ -r "$DOTS_STAMP" ] && read -r next_check < "$DOTS_STAMP"
		[[ "$next_check" =~ ^[0-9]+$ ]] || next_check=0
		(( now >= next_check )) && do_check=1
	fi
fi

if (( do_check )); then
	[ -d "${DOTS_STAMP%/*}" ] || mkdir -p "${DOTS_STAMP%/*}"
	echo $(( now + DOTS_CHECK_INTERVAL )) > "$DOTS_STAMP"

	upstream=""
	if ! GIT_TERMINAL_PROMPT=0 timeout "$DOTS_FETCH_TIMEOUT" git fetch -q 2>/dev/null; then
		echo $(( now + DOTS_RETRY_INTERVAL )) > "$DOTS_STAMP"
		echo -e >&2 "Couldn't reach github to check for dotfile updates (will retry in $(( DOTS_RETRY_INTERVAL / 60 )) min, or run 'dots-update')\n"
	elif ! upstream=$(git rev-parse -q --verify '@{upstream}'); then
		# shellcheck disable=SC2088 # literal ~ in a message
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
			old_head=$(git rev-parse HEAD)
			if git merge --ff-only -q "$upstream"; then
				echo "Dotfiles have been updated, reinstalling dots"
				~/.config/installdots.sh
				echo "Updated and installed dotfiles"
				echo "If prerequesites have changed, you may need to run ~/.config/install.sh"
				# Change log last, so it isn't scrolled away by installdots' output
				DOTS_CHANGELOG_MAX=${DOTS_CHANGELOG_MAX:-20}
				changes=$(git rev-list --count "$old_head"..HEAD)
				echo "Dotfile update installed $changes commit(s):"
				git log --format='  %h %an: %s' -n "$DOTS_CHANGELOG_MAX" "$old_head"..HEAD
				if (( changes > DOTS_CHANGELOG_MAX )); then
					echo "  ... and $(( changes - DOTS_CHANGELOG_MAX )) more: git -C ~/.config log ${old_head:0:7}..HEAD"
				fi
				echo
			else
				echo >&2 "Couldn't fast-forward ~/.config (local changes or diverged), not updating"
			fi
		fi
	fi
fi

popd > /dev/null || exit 1
