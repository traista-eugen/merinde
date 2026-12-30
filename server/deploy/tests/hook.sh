# shellcheck shell=bash
# For scripts/check-deploy.sh, as BASH_ENV: runs $DO once, just before server/deploy/merinde (or fetch-backup.sh) gets to the command
# $AT, a pattern such as "cmd_update:swap_in" (function:command). /tmp/did says that it happened. merinde also runs
# itself, so whoever uses this deletes that file first.
case ${0##*/} in merinde | fetch-backup.sh) ;; *) return 0 ;; esac
set -o functrace
# shellcheck disable=SC2053 # a pattern on purpose
trap 'if [[ ! -e /tmp/did && "${FUNCNAME[0]:-}:$BASH_COMMAND" == $AT ]]; then : > /tmp/did; eval "$DO"; fi' DEBUG
