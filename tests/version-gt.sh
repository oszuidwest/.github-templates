#!/usr/bin/env bash
# Checks the version_gt function of a release workflow against SemVer
# precedence. Usage: tests/version-gt.sh [workflow.yml]
set -euo pipefail

file="${1:-$(dirname "$0")/../.github/workflows/wp-release.yml}"

# Pull the function out of the YAML run block and strip its indent.
func=$(awk '
  /^ *version_gt\(\) \{$/ { indent = $0; sub(/[^ ].*/, "", indent); on = 1 }
  on { print substr($0, length(indent) + 1) }
  on && $0 == indent "}" { exit }
' "$file")
[ -n "$func" ] || { echo "version_gt not found in $file" >&2; exit 1; }
eval "$func"

# Each line: lower, then "<" or "=", then the other version.
cases='
1.0.0-rc.1 < 1.0.0
1.0.0-rc.1 < 1.0.0-rc.2
1.0.0-rc.2 < 1.0.0-rc.10
1.0.0-beta < 1.0.0-rc.1
1.0.0 < 1.0.1
1.9.0 < 1.10.0
1.0.0 = 1.0.0
1.0.0-rc.1 = 1.0.0-rc.1
1.0.0 = v1.0.0
v1.0.0 < 1.0.1
1.0.0-rc.1 < v1.0.0
1.9.9 < 2.0.0-rc.1
1.0.0 < 1.0.1-alpha.1
1.0.0-alpha < 1.0.0-alpha.1
1.0.0-alpha.1 < 1.0.0-alpha.beta
1.0.0-alpha.beta < 1.0.0-beta
1.0.0-beta < 1.0.0-beta.2
1.0.0-beta.2 < 1.0.0-beta.11
1.0.0-beta.11 < 1.0.0-rc.1
1.0.0-1 < 1.0.0-alpha
1.0.0-RC.1 < 1.0.0-rc.1
1.0.0-rc.20261129123456000000 < 1.0.0-rc.20261129123456000001
1.0.0-rc.9 < 1.0.0-rc.10000000000000000000
1.0.0-rc.1+build.5 < 1.0.0-rc.2
1.0.0+build.1 = 1.0.0
'

fail=0
check() { # check <a> <b> <want>: want is gt or not
  local got=not
  if version_gt "$1" "$2"; then got=gt; fi
  if [ "$got" != "$3" ]; then
    echo "FAIL: version_gt $1 $2 gave $got, want $3"
    fail=1
  fi
}
while read -r low op high; do
  [ -n "$low" ] || continue
  if [ "$op" = "<" ]; then
    check "$high" "$low" gt
  else
    check "$high" "$low" not
  fi
  check "$low" "$high" not
done <<< "$cases"

[ "$fail" = 0 ] && echo "version_gt: all cases pass ($file)"
exit "$fail"
