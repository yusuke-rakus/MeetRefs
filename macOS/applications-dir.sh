#!/bin/bash
set -eu

if [[ -n "${MEET_DOCS_APPLICATIONS_DIR:-}" ]]; then
  printf '%s\n' "$MEET_DOCS_APPLICATIONS_DIR"
elif [[ -d "$HOME/Applications/Meet Docs.app" || ! -w /Applications ]]; then
  printf '%s\n' "$HOME/Applications"
else
  printf '%s\n' /Applications
fi
