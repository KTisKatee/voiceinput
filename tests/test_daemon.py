import json

from voiceinput.daemon import _handle_line, _load_audio


class FakeTranscriber:
    def transcribe(self, audio, language=None):
        return "hello"


def _make_wav(tmp_path):
    import numpy as np
    import wave
    path = tmp_path / "seg.wav"
    with wave.open(str(path), "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(16000)
        wav.writeframes(np.zeros(1600, dtype="<i2").tobytes())
    return str(path)


def test_pcm_int16_mono_and_stereo(tmp_path):
    import numpy as np
    import wave
    for channels, samples, expected in [
        (1, [0, 16384, -32768], [0, .5, -1]),
        (2, [16384, 0, -32768, 0], [.25, -.5]),
    ]:
        path = tmp_path / f"{channels}.wav"
        with wave.open(str(path), "wb") as wav:
            wav.setnchannels(channels)
            wav.setsampwidth(2)
            wav.setframerate(16000)
            wav.writeframes(np.array(samples, dtype="<i2").tobytes())
        result = _load_audio(path)
        assert result.dtype == np.float32
        np.testing.assert_allclose(result, expected)


def test_pcm_int32_mono(tmp_path):
    import numpy as np
    import wave
    path = tmp_path / "int32.wav"
    with wave.open(str(path), "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(4)
        wav.setframerate(16000)
        wav.writeframes(np.array([0, 1073741824, -2147483648], dtype="<i4").tobytes())
    result = _load_audio(path)
    assert result.dtype == np.float32
    np.testing.assert_allclose(result, [0, .5, -1])


def test_id_echoed_on_success(tmp_path):
    wav = _make_wav(tmp_path)
    resp = _handle_line(FakeTranscriber(), json.dumps({"id": 7, "wav": wav, "language": "en"}))
    assert resp == {"text": "hello", "id": 7}


def test_id_echoed_on_error(tmp_path):
    resp = _handle_line(FakeTranscriber(), json.dumps({"id": 3, "wav": "/nonexistent.wav"}))
    assert resp["id"] == 3
    assert "error" in resp and "text" not in resp


def test_no_id_means_no_id_key(tmp_path):
    wav = _make_wav(tmp_path)
    resp = _handle_line(FakeTranscriber(), json.dumps({"wav": wav}))
    assert resp == {"text": "hello"}


def test_parse_failure_has_no_id():
    resp = _handle_line(FakeTranscriber(), "{not json")
    assert "error" in resp and "id" not in resp
