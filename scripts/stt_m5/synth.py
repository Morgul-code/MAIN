"""Generate only the fixed synthetic corpus into a new directory."""
import csv
from pathlib import Path
import subprocess
import sys
import wave

dest = Path(sys.argv[1])
dest.mkdir()
with Path(__file__).with_name("corpus.tsv").open() as f:
    for i, (_, rate, phrase) in enumerate(csv.reader(f, delimiter="\t")):
        path = dest / f"{i:02}.wav"
        subprocess.run(["say", "-v", "Milena", "-r", rate, "-o", str(path),
                        "--data-format=LEI16@16000", phrase], check=True)
        with wave.open(str(path)) as audio:
            assert audio.getnframes() > 16000
