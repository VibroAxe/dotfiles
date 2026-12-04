#!/bin/bash

if grep -qE "(microsoft)" /proc/version &> /dev/null ; then
	_SSH_IS_WSL=1
else
	_SSH_IS_WSL=0
fi

# True if something is answering on $SSH_AUTH_SOCK.
# ssh-add -l exits 0 (has keys) or 1 (no keys) when it can talk to the agent,
# 2 when it can't connect, and timeout returns 124 if the relay hangs.
agent_alive() {
	[ -S "$SSH_AUTH_SOCK" ] || return 1
	timeout 1s ssh-add -l >/dev/null 2>&1
	[ $? -le 1 ]
}

create_agent() {
	rm -f "$SSH_AUTH_SOCK_FILE"
	export SSH_AUTH_SOCK=$SSH_AUTH_SOCK_FILE
	if [ $_SSH_IS_WSL -eq 1 ]; then
		export SSH_AGENT_TYPE=wsl2
		# Kill any previous relay for this socket so we never leak socat processes
		pkill -u "$USER" -f "socat UNIX-LISTEN:$SSH_AUTH_SOCK_FILE," 2>/dev/null
		(setsid nohup socat "UNIX-LISTEN:$SSH_AUTH_SOCK_FILE,fork" "EXEC:$HOME/.ssh/wsl2-ssh-pageant.exe" >/dev/null 2>&1 &)
		# Give socat a moment to create the socket
		for _ in 1 2 3 4 5 6 7 8 9 10; do
			[ -S "$SSH_AUTH_SOCK_FILE" ] && break
			sleep 0.05
		done
	else
		export SSH_AGENT_TYPE=openssh
		eval "$(ssh-agent -a "$SSH_AUTH_SOCK_FILE" -s)" > /dev/null
	fi
}

export SSH_AUTH_SOCK_FILE=~/.ssh/sock/${HOSTNAME}_ssh_auth_sock;
mkdir -p ~/.ssh/sock

# ssh-agent configuration
if [ -n "${SSH_AUTH_SOCK:-}" ] && [ "$SSH_AUTH_SOCK" != "$SSH_AUTH_SOCK_FILE" ]; then
	# Using existing SSH_AUTH_SOCK (probably forwarded by ssh)
	echo "Remapping existing SSH_AUTH_SOCK to $SSH_AUTH_SOCK_FILE"
	if [[ -S "$SSH_AUTH_SOCK" && ! -h "$SSH_AUTH_SOCK" ]]; then
		ln -sf "$SSH_AUTH_SOCK" "$SSH_AUTH_SOCK_FILE";
	fi
	export SSH_AUTH_SOCK=$SSH_AUTH_SOCK_FILE;
	export SSH_AGENT_TYPE=remote
else
	export SSH_AUTH_SOCK=$SSH_AUTH_SOCK_FILE;
	if [ -h "$SSH_AUTH_SOCK_FILE" ] && agent_alive; then
		# Still-live forwarded agent from an ssh session (e.g. a new tmux pane)
		export SSH_AGENT_TYPE=remote
	elif agent_alive; then
		# Reuse the local agent/relay that is already listening
		if [ $_SSH_IS_WSL -eq 1 ]; then
			export SSH_AGENT_TYPE=wsl2
		else
			export SSH_AGENT_TYPE=openssh
		fi
	else
		create_agent
	fi
fi


ssh() {

	if [[ -v TMUX ]]; then
		tmux rename-window "ssh: $(echo "$*" | rev | cut -d ' ' -f1 | rev | cut -d . -f 1)"
		# Remote hosts may not have tmux-256color terminfo; screen-256color is universal
		TERM=screen-256color ssh_connect "$@"
		tmux set-window-option automatic-rename "on" 1>/dev/null
	else
		ssh_connect "$@"
	fi

}

ssh_connect() {
	load-ssh-keys
	command ssh "$@"
}

load-ssh-keys() {
	agent_alive || create_agent
	if [[ "$SSH_AGENT_TYPE" == "openssh" ]] && ! ssh-add -l >/dev/null 2>&1; then
		# We can only add ssh keys on local ssh agents
		ssh-add
		usb_keys=$(find /mnt/ -maxdepth 3 -name "id_[a-z,0-9]*" -not -name "id_*.pub" 2>/dev/null)
		# shellcheck disable=SC2086 # deliberately split into one argument per key
		[ -n "$usb_keys" ] && ssh-add $usb_keys
	fi
}
