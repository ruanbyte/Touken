#!/bin/zsh
# The same reviewed assets are used by local builds, tests and the Mac release.
set -eu
cd "$0:A:h/.."
dest=${1:?Missing marks directory}
mkdir -p "$dest"
cp marks/{codex,claude,grok,gemini,copilot,cline,github}.svg marks/antigravity.png \
   marks/{opencode,kilo}-{light,dark}.svg marks/{Kilo,Octicons}-LICENSE.txt marks/NOTICE.md "$dest/"
