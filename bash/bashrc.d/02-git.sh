#!/bin/bash

git-connect() {
	# Make sure ssh keys are loaded before any command that talks to a remote
	case "$1" in
		clone|fetch|pull|push) load-ssh-keys ;;
	esac
	command git "$@"
}

alias git="git-connect"
