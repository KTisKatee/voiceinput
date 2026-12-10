"""Inference daemon driven by the native Swift app.

Keeps the Qwen3-ASR model resident and answers one request per line of stdin.

Protocol (one JSON object per line):
  request:  {"wav": "/path/to/mono-16k.wav", "language": "en"}   (optional "id": int)
  response: {"text": "..."}  |  {"error": "..."}   ("id" echoed back when the request had one)
On startup it emits {"ready": true} once the model is constructed, so the app
knows when the first transcription will be fast.
"""
import json
import sys
import wave

import numpy as np

from voiceinput.transcriber import Transcriber


def _load_audio(path):
    with wave.open(str(path), "rb") as wav:
        channels = wav.getnchannels()
        width = wav.getsampwidth()
        if width not in (2, 4):
            raise ValueError(f"Unsupported PCM sample width: {width}")
        data = np.frombuffer(wav.readframes(wav.getnframes()),
                             dtype="<i2" if width == 2 else "<i4")
        if channels > 1:
            data = data.reshape(-1, channels)
    if data.dtype == np.int16:
        audio = data.astype("float32") / 32768.0
    elif data.dtype == np.int32:
        audio = data.astype("float32") / 2147483648.0
    else:
        audio = data.astype("float32")
    if audio.ndim > 1:                      # stereo -> mono
        audio = audio.mean(axis=1)
    return audio


def _emit(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def _handle_line(transcriber, line):
    """One request line -> one response dict. The id is extracted before any
    work so even the error path can echo it; only a JSON-parse failure may
    produce an id-less error."""
    req_id = None
    try:
        request = json.loads(line)
        if isinstance(request, dict):
            req_id = request.get("id")
        audio = _load_audio(request["wav"])
        text = transcriber.transcribe(audio, language=request.get("language"))
        response = {"text": text}
    except Exception as exc:
        response = {"error": str(exc)}
    if req_id is not None:
        response["id"] = req_id
    return response


def main():
    transcriber = Transcriber()
    _emit({"ready": True})
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        _emit(_handle_line(transcriber, line))


if __name__ == "__main__":
    main()
