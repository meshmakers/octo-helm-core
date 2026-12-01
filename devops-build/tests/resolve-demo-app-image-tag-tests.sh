#!/usr/bin/env bash
# Tests of devops-build/resolve-demo-app-image-tag.sh (AB#10273): the dev chart of octo-mesh-demo-app pins the image of
# the newest succeeded main build of octo-frontend-libraries-CI. Needs only bash. Run from anywhere.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../resolve-demo-app-image-tag.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail=0

answer() { # answer <name> <json>
  printf '%s' "$2" > "$TMP/$1.json"
  echo "$TMP/$1.json"
}

expect_tag() { # expect_tag <description> <expected tag> <file>
  local out
  if out="$("$SCRIPT" "$3" 2>/dev/null)" && [ "$out" = "$2" ]; then echo "ok   - $1"; else echo "FAIL - $1 (got '${out:-}')"; fail=1; fi
}

expect_fail() { # expect_fail <description> <expected message part> <file...>
  local err
  if err="$("$SCRIPT" "${@:3}" 2>&1 >/dev/null)"; then echo "FAIL - $1 (succeeded)"; fail=1; return; fi
  if grep -qF -- "$2" <<<"$err"; then echo "ok   - $1"; else echo "FAIL - $1 (wrong error: $err)"; fail=1; fi
}

# The shape Azure DevOps answers (trimmed): nested objects (definition, repository, requestedFor) carry no buildNumber.
expect_tag "newest succeeded main build is the tag" "0.1.2612.1013-main" "$(answer one '{"count":1,"value":[{"_links":{},"properties":{},"id":156100,"buildNumber":"0.1.2612.1013-main","status":"completed","result":"succeeded","definition":{"id":86,"name":"octo-frontend-libraries-CI"},"sourceBranch":"refs/heads/main","sourceVersion":"ebf718d8805b98bb835585f6bb99aff9ce555661"}]}')"
expect_tag "pretty-printed answer" "0.1.2612.1012-main" "$(answer pretty '{
  "count": 1,
  "value": [ { "id": 156042, "buildNumber": "0.1.2612.1012-main", "result": "succeeded" } ]
}')"
expect_tag "first build wins when the answer holds more than one" "0.1.2612.1013-main" "$(answer two '{"count":2,"value":[{"buildNumber":"0.1.2612.1013-main"},{"buildNumber":"0.1.2612.1012-main"}]}')"
expect_fail "no build fails" "holds no succeeded main build" "$(answer none '{"count":0,"value":[]}')"
expect_fail "missing count fails" "holds no succeeded main build" "$(answer nocount '{"value":[]}')"
expect_fail "a PR build number fails" "is not a main build number" "$(answer pr '{"count":1,"value":[{"buildNumber":"0.1.2612.1013-pr405"}]}')"
expect_fail "a release build number fails" "is not a main build number" "$(answer release '{"count":1,"value":[{"buildNumber":"3.5.91"}]}')"
expect_fail "a number with a quote or space fails" "is not a main build number" "$(answer quote '{"count":1,"value":[{"buildNumber":"0.1.2612.1013-main x"}]}')"
expect_fail "an error page fails" "holds no succeeded main build" "$(answer html '<html>Sign in</html>')"
expect_fail "no file fails" "no readable builds answer" "$TMP/missing.json"

exit $fail
