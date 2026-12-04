#!/bin/bash

# Review and install a pending dotfile update that wasn't installed
# automatically (commits not signed by my key, e.g. GitHub web editor or
# Codespaces). Re-fetches and re-checks, then asks with no timeout.
dots-update() {
	~/.config/bash/updatedots.sh --resume
}
