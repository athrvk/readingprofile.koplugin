#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Makes dist/readingprofile.koplugin.zip from the last commit, and its checksum.
# Only what the plugin needs on a device goes in; files that aren't committed don't.
# readingprofile_nn.lua runs small nets. No model has one so far, so it stays out.
set -eu
cd "$(dirname "$0")/.."
name=readingprofile.koplugin
mkdir -p dist
rm -f "dist/$name.zip" "dist/$name.zip.sha256"
if [ -n "$(git status --porcelain)" ]; then
    echo "Note: there are changes that aren't committed. They are not in the zip." >&2
fi
git archive --format=zip --prefix="$name/" -o "dist/$name.zip" HEAD -- \
    LICENSE README.md _meta.lua main.lua 'readingprofile_*.lua' data fonts l10n models \
    ':(exclude)readingprofile_nn.lua' ':(exclude)l10n/*.pot'
(cd dist && sha256sum "$name.zip" > "$name.zip.sha256")
cat "dist/$name.zip.sha256"
