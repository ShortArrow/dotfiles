#!/usr/bin/env bash
# The machine guards now live in pretooluse.py, which runs them with the other
# command checks in one process. This keeps the old name for its tests.
exec "$(command -v python || command -v python3)" "$(dirname "${BASH_SOURCE[0]}")/pretooluse.py" --only machine-guards
