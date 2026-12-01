#!/usr/bin/env bash
# AB#10273: the image tag the octo-mesh-demo-app chart of a main build pins as its appVersion.
#
# The demo-app image is built by octo-frontend-libraries-CI and tagged with that pipeline's build number
# (e.g. 0.1.2612.1013-main). This repository's own build number names another pipeline, so a dev chart packaged with
# --app-version $(Build.BuildNumber) pulled whatever libraries image happened to carry the same number (or none).
# Instead, a main build pins the newest succeeded main build of octo-frontend-libraries-CI: an image that exists, built
# from main, and fixed in the chart (image.tag stays empty, the chart's appVersion is the tag).
#
# Usage: resolve-demo-app-image-tag.sh <file>
#   <file> holds the answer of the Azure DevOps "Builds - List" call
#   (definitions=<id>&branchName=refs/heads/main&resultFilter=succeeded&statusFilter=completed
#    &queryOrder=finishTimeDescending&$top=1).
# Prints the build number of that build. Fails (exit 1, message on stderr) when the answer holds no build or the
# number is not a main build number, so the chart is never packaged with an unknown tag.
set -euo pipefail

file="${1:-}"
if [ -z "$file" ] || [ ! -r "$file" ]; then
  echo "resolve-demo-app-image-tag: no readable builds answer given" >&2
  exit 1
fi

# The list answer is {"count":N,"value":[{...,"buildNumber":"...",...}]}; with $top=1 it holds one build. Plain text
# matching keeps the step free of python/jq on the agent; a nested object never carries a "buildNumber" key.
count="$(grep -o '"count":[[:space:]]*[0-9]*' "$file" | head -n 1 | grep -o '[0-9]*$' || true)"
if [ "${count:-0}" -lt 1 ]; then
  echo "resolve-demo-app-image-tag: the answer holds no succeeded main build" >&2
  exit 1
fi

tag="$(grep -o '"buildNumber":[[:space:]]*"[^"]*"' "$file" | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/' || true)"
if ! [[ "$tag" =~ ^[0-9]+\.[0-9]+\.[0-9]{4}\.[0-9]+-main$ ]]; then
  echo "resolve-demo-app-image-tag: '$tag' is not a main build number (<major>.<minor>.<yyMM>.<day+rev>-main)" >&2
  exit 1
fi

echo "$tag"
