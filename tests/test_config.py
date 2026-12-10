import os
import importlib
import pytest
from voiceinput import config

@pytest.mark.skipif(not os.path.isdir(config.QWEN3_MODEL_PATH),
                    reason="model not present in models/ (see README)")
def test_model_path_exists():
    assert os.path.isdir(config.QWEN3_MODEL_PATH), config.QWEN3_MODEL_PATH

def test_sane_defaults():
    assert config.SAMPLE_RATE == 16000
    assert config.DEFAULT_LANGUAGE == "zh"
    assert config.LANGUAGES == ["zh", "en", "sv"]


def test_model_path_environment_override(monkeypatch, tmp_path):
    model_dir = tmp_path / "bundled model"
    try:
        with monkeypatch.context() as env:
            env.setenv("VOICEINPUT_MODEL_DIR", str(model_dir))
            assert importlib.reload(config).QWEN3_MODEL_PATH == str(model_dir)
            env.delenv("VOICEINPUT_MODEL_DIR")
            assert importlib.reload(config).QWEN3_MODEL_PATH == config._DEFAULT_QWEN3_MODEL_PATH
    finally:
        importlib.reload(config)
