"""What the person in the film says: when each word comes, and how loud it is. spoken.py <audio folder>"""
import json, math, struct, sys, wave
from pathlib import Path

here = Path(sys.argv[1])
notes = json.loads((here / "lines.json").read_text())
lines = notes if isinstance(notes, list) else notes["lines"]
line = next(one for one in lines if one["id"] == "you")
name = next(key for key in line["words"][0] if key not in ("start", "end", "score"))
sound = wave.open(str(here / "voice.wav"))
rate, each, start = sound.getframerate(), 0.05, line["start"] - 0.35
levels = []
for step in range(int((line["end"] - start + 0.3) / each)):
    sound.setpos(int((start + step * each) * rate))
    block = sound.readframes(int(each * rate))
    values = struct.unpack(f"<{len(block) // 2}h", block)
    levels.append(math.sqrt(sum(v * v for v in values) / len(values)) / 32768)
top = max(levels)
json.dump({"words": [{"word": word[name].rstrip(","), "at": word["start"]} for word in line["words"]], "late": round(next(one for one in lines if one["id"] == "night1")["start"] - 84.24, 2), "from": start, "each": each,
           "levels": [round(min(1, (level / top) ** 0.6), 3) for level in levels]}, (here / "spoken.json").open("w"), ensure_ascii=False)
