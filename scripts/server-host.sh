#!/bin/sh
# The host of an origin, for the app's signature (SERVER_HOST): scripts/server-host.sh https://test.example.com:8443
# Without the port: Apple's form for an associated domain has none.
set -eu
host=
case "$1" in https://*) host=${1#https://} host=${host%%[:/]*} ;; esac
[ -n "$host" ] || { echo "error: not an https address: $1" >&2; exit 1; }
echo "$host"
