#!/bin/bash
# Double-click in Finder to retry only the registration step in the Mac login session.
set -euo pipefail
cd "$(dirname "$0")/.."
exec ./scripts/deploy.sh --refresh-only
