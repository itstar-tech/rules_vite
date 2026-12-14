#!/usr/bin/env bash

set -o errexit -o nounset -o pipefail

TAG=$1
VERSION="${TAG#v}"
PREFIX="rules_vite-${VERSION}"
ARCHIVE="rules_vite-${VERSION}.tar.gz"

git archive --format=tar --prefix="${PREFIX}/" "${TAG}" | gzip -n > "${ARCHIVE}"

cat << EOF
## Using Bzlmod

Add to your \`MODULE.bazel\` file:

\`\`\`starlark
bazel_dep(name = "itstar_rules_vite", version = "${VERSION}")
\`\`\`
EOF
