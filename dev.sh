#!/bin/sh
set -eu
workspace=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
# Panel can be attached here once it has its own development entry.
exec sh "$workspace/GSM-agent/dev.sh"
