"""The spoken lines as subtitles, which a player shows only when asked. subtitles.py <audio folder>"""
import json, sys
from pathlib import Path

here = Path(sys.argv[1])
notes = json.loads((here / "lines.json").read_text())
lines = notes if isinstance(notes, list) else notes["lines"]


def clock(seconds):
    whole = round(seconds * 1000)
    return f"{whole // 3600000:02}:{whole // 60000 % 60:02}:{whole // 1000 % 60:02},{whole % 1000:03}"


blocks = []
for at, line in enumerate(lines):
    until = min(line["end"] + 0.5, lines[at + 1]["start"] - 0.05 if at + 1 < len(lines) else line["end"] + 1)
    blocks.append(f"{at + 1}\n{clock(line['start'])} --> {clock(until)}\n{line['text']}\n")
(here / "words.srt").write_text("\n".join(blocks))
