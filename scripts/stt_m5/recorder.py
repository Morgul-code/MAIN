"""Offline batch probe. No Recorder launch, watch directory or settings access.
API: https://github.com/handy-computer/transcribe.cpp/blob/63a44d9/include/transcribe.h
"""
import array
import ctypes as c
from pathlib import Path
import sys
import time
import wave

framework = "/Applications/Recorder.app/Contents/Frameworks/CTranscribe.framework/CTranscribe"
model = Path.home() / "Library/Application Support/Recorder/Models/parakeet-tdt-0.6b-v3-F32.gguf"
lib = c.CDLL(framework)
ptr = c.c_void_p
lib.transcribe_version_commit.restype = c.c_char_p
if lib.transcribe_version_commit() != b"63a44d9":
    raise RuntimeError("Review CTranscribe ABI before using another build")
lib.transcribe_open.argtypes = [c.c_char_p, ptr, ptr, c.POINTER(ptr)]
lib.transcribe_run.argtypes = [ptr, c.POINTER(c.c_float), c.c_int, ptr]
lib.transcribe_full_text.argtypes = [ptr]
lib.transcribe_full_text.restype = c.c_char_p
lib.transcribe_session_free.argtypes = [ptr]
lib.transcribe_session_free.restype = None


def check(status):
    if status:
        raise RuntimeError(f"CTranscribe status {status}")


session = ptr()
start = time.perf_counter()
check(lib.transcribe_open(bytes(model), None, None, c.byref(session)))
try:
    print("OPEN_MS", round(1000 * (time.perf_counter() - start)))
    for i in range(12):
        start = time.perf_counter()
        with wave.open(str(Path(sys.argv[1]) / f"{i:02}.wav")) as audio:
            if audio.getparams()[:3] != (1, 2, 16000):
                raise ValueError("Expected mono PCM16 16 kHz")
            samples = array.array("h", audio.readframes(audio.getnframes()))
        floats = array.array("f", (s / 32768 for s in samples))
        pcm = (c.c_float * len(floats)).from_buffer(floats)
        check(lib.transcribe_run(session, pcm, len(pcm), None))
        result = lib.transcribe_full_text(session).decode()
        print("PARAKEET", i, int(1000 * (time.perf_counter() - start)), result, sep="\t")
finally:
    lib.transcribe_session_free(session)
