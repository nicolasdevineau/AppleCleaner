#!/bin/bash
# Modified in the PwareCleaner fork of Pearcleaner (the git history shows the changes).
SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
exec "$SCRIPT_DIR/../MacOS/PwareCleaner" ask-password
