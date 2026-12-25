#!/bin/zsh
# Makes the film of the app: film.sh [build] [voice] [play] [join]. With no words after it, all four.
zmodload zsh/mathfunc
#   build  the film program, with the app's own window in it
#   voice  the story from script.json, with the free voice in ~/crayon-pilot (Kokoro)
#   play   the script in a real window behind everything else, recorded (as long as the film)
#   join   camera, pointer, keys, sky and sound: ../Bellboard film.mp4
# Work goes to WORK (a folder in the temporary one, unless it is set). Only made-up sessions are shown.
set -euo pipefail
here=${0:A:h}; work=${WORK:-${TMPDIR:-/tmp}/bellboard-film}; crayon=~/crayon-pilot
music=$crayon/music/holiznacc0-morning-coffee.mp3
mkdir -p $work/audio $work/take; ln -sfn $work/audio $work/take/audio
film=$work/build/release/Film
for step in ${@:-build voice play join}; do case $step in
build)
  for part in Buddies Screen Board; do rsync -a --delete $here/../app/Sources/$part/ $here/Sources/$part/; done
  # The script plays the pretend engine of the sample, so it has to see it. Nothing else differs from the app.
  sed -i '' 's/^private final class Pretend/final class Pretend/; s/^    private func /    func /; s/^    private static /    static /' $here/Sources/Board/Sample.swift
  swift build -c release -Xswiftc -enable-testing --package-path $here --scratch-path $work/build ;;
voice)
  HF_HUB_OFFLINE=1 ~/explainer-system/.venv/bin/python $crayon/tools/voice.py $here/script.json $work/audio
  python3 -I $here/spoken.py $work/audio ;;
play) $film play $work/take ;;
join)
  long=$(python3 -I -c 'import json,sys; print(round(100 + json.load(open(sys.argv[1]))["late"], 3))' $work/take/notes.json)
  a=$((int(long / 3))); b=$((a * 2)); cd $work/take
  $film cut . 1.mp4 0 $a & one=$!; $film cut . 2.mp4 $a $b & two=$!; $film cut . 3.mp4 $b $long & three=$!
  wait $one; wait $two; wait $three
  print -l "file 1.mp4" "file 2.mp4" "file 3.mp4" > parts.txt
  $here/sound.sh $work/audio $long $music
  python3 -I $here/subtitles.py $work/audio
  ffmpeg -loglevel error -y -f concat -i parts.txt -i $work/audio/mix.wav -i $work/audio/words.srt -map 0:v -map 1:a -map 2:s \
    -c:v libx264 -preset medium -crf 19 -pix_fmt yuv420p -color_primaries bt709 -color_trc bt709 -colorspace bt709 -c:a aac -b:a 192k -c:s mov_text -metadata:s:s:0 language=eng \
    -disposition:s:0 0 -movflags +faststart -t $long "$here/../Bellboard film.mp4"
  rm -f 1.mp4 2.mp4 3.mp4 ;;
*) echo "film.sh [build] [voice] [play] [join]" >&2; exit 2 ;;
esac; done
