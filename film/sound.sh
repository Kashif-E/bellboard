#!/bin/zsh
# Voice, quiet music under it, and the chime the fox was asked for. sound.sh <audio folder> <seconds> <music>
set -euo pipefail
cd $1; long=$2; music=$3
# The music makes way for the voice, and is there on its own at the start, between scenes and at the end.
ffmpeg -loglevel error -y -i voice.wav -i $music -f lavfi -i "aevalsrc='0.16*exp(-3.2*t)*sin(2*PI*1046.5*t)+0.10*exp(-2.6*t)*sin(2*PI*1568*t)+0.05*exp(-5*t)*sin(2*PI*3140*t)':s=48000:d=2.5" -filter_complex "
[0]aformat=channel_layouts=stereo,apad=whole_dur=${long},asplit[voice][key];
[1]aresample=48000,atrim=0:${long},loudnorm=I=-25:TP=-4:LRA=7,aresample=48000,afade=t=in:d=0.8,afade=t=out:st=$((long-4)):d=3.8[bed];
[bed][key]sidechaincompress=threshold=0.02:ratio=3.2:attack=120:release=900[low];
[2]aformat=channel_layouts=stereo,adelay=74950|74950,apad=whole_dur=${long}[chime];
[voice][low][chime]amix=inputs=3:normalize=0,atrim=0:${long},alimiter=limit=0.84:level=false" -ar 48000 mix.wav
ffmpeg -hide_banner -nostats -i mix.wav -af ebur128=peak=true -f null - 2>&1 | grep -E "I:|Peak:" | tail -2
