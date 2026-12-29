#!/usr/bin/env bash
# The signing-key cache check now lives in pretooluse.py, which runs it with
# the other command checks in one process. This keeps the old name for its tests.
exec "$(command -v python || command -v python3)" "$(dirname "${BASH_SOURCE[0]}")/pretooluse.py" --only gpg-cache
