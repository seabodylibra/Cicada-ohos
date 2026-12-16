#!/usr/bin/env bash
set -euo pipefail
root="$(git rev-parse --show-toplevel)"
cd "$root"
if ! git remote get-url upstream >/dev/null 2>&1; then
  git remote add upstream https://github.com/wquguru/cicada.git
fi
git fetch upstream main
git diff --stat HEAD...upstream/main -- AGENTS.md android Resources Sources Tests linux/native linux/models
git log --oneline HEAD..upstream/main -- android Resources Sources Tests linux/native linux/models
