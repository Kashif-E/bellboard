#!/bin/bash
# shoot.sh <outdir> [file?query=name ...]  draws each artboard at 2x
S=/private/tmp/claude-501/s/340218475994/scratchpad; P=$S/canvas/project; O=$1; shift; mkdir -p $O; cp $S/view/support.js $P/support.js
cd $P; python3 -m http.server 8931 --bind 127.0.0.1 >/dev/null 2>&1 & SV=$!; sleep 1; D=$(mktemp -d $S/view/prof.XXXX)
C="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
for a in "$@"; do n=${a##*=>}; u=${a%%=>*}; sz=${W:-1280},${H:-820}
 "$C" --headless=new --user-data-dir=$D --hide-scrollbars --force-device-scale-factor=${X:-2} --window-size=$sz --virtual-time-budget=2500 --enable-logging=stderr --screenshot=$O/$n.png "http://127.0.0.1:8931/$u" 2> $O/$n.log; grep CONSOLE $O/$n.log | grep -v favicon | sort | uniq -c | head -5; done
kill $SV; rm -rf $D $P/support.js
