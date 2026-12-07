#!/bin/sh
set -eu
workspace=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
exec sh "$workspace/GSM-agent/dev.sh" --with-panel "$@"
