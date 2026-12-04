#!/bin/bash
#alias tmux-next to tmux if present
if command -v tmux-next >/dev/null; then
	alias tmux='tmux-next -2'
else
	alias tmux="tmux -2"
fi


tmuxr() {
	if [[ $# -eq 0 ]]; then
		#If no host, reconnect to the existing session or start a new one if none exists
		tmux a || tmux
	else
		#if [ "$(ps -p $(ps -p $$ -o ppid=) -o comm=)" = "tmux" ]; then
		if [[ -v TMUX ]]; then
			#tmux rename-window "$(echo $* | cut -d . -f 1)"
			tmux rename-window "tmux: $(echo "$*" | rev | cut -d ' ' -f1 | rev | cut -d . -f 1)"
			 { ( sleep 1 && tmux source-file ~/.config/tmux/tmux-enterremote.conf) & disown; } 2>/dev/null && TERM=tmux-256color ssh_connect "$@" -t -C "tmux a || tmux"
			tmux source-file ~/.config/tmux/tmux-leaveremote-commands.conf
			tmux set-window-option automatic-rename "on" 1>/dev/null
		else
			ssh_connect "$@" -t "bash -l -c \"tmux a || tmux\""
		fi
	fi

}

ssh-tmux() {
	tmuxr "$@"
}

tmux-ssh() {
	tmuxr "$@"
}


