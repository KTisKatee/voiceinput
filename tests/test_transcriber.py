import numpy as np
import pytest
from voiceinput.transcriber import Transcriber
from voiceinput import config
import os

needs_model = pytest.mark.skipif(not os.path.isdir(config.QWEN3_MODEL_PATH),
                                 reason="model not present in models/ (see README)")


# --- 引擎选择 ---

@needs_model
def test_default_engine_is_qwen3():
    t = Transcriber()
    assert t.engine_name == "qwen3"


def test_missing_model_raises():
    with pytest.raises(FileNotFoundError):
        Transcriber(qwen3_model_path="/no/such/qwen3/model")


# --- 空输入：不应加载任何模型，快速返回 ---

@needs_model
def test_empty_audio_returns_empty():
    t = Transcriber()
    assert t.transcribe(np.zeros(0, dtype="float32"), language="zh") == ""


# --- 真模型转写（慢） ---

@pytest.mark.slow
@needs_model
def test_qwen3_transcribe_silence_returns_str():
    t = Transcriber()
    audio = np.zeros(config.SAMPLE_RATE, dtype="float32")
    assert isinstance(t.transcribe(audio, language="zh"), str)
