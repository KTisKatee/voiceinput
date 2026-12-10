import os

from voiceinput import config


def _vocab_hint():
    """Comma-joined hotword list, or None. Fed to Qwen3-ASR as context."""
    if not config.VOCABULARY:
        return None
    return ", ".join(config.VOCABULARY)


class _Qwen3Engine:
    """Qwen3-ASR (mlx-audio) engine. Punctuated output, hotword injection.

    The model loads lazily — empty audio never triggers a load, keeping the
    first push-to-talk response predictable.
    """

    name = "qwen3"

    def __init__(self, model_path):
        self._model_path = model_path
        self._model = None

    def _ensure_model(self):
        if self._model is None:
            from mlx_audio.stt.utils import load_model
            self._model = load_model(self._model_path)
        return self._model

    def transcribe(self, audio, language):
        lang = language or config.DEFAULT_LANGUAGE
        model = self._ensure_model()
        kwargs = {"temperature": 0.0}
        if lang:
            kwargs["language"] = lang
        hint = _vocab_hint()
        if hint:
            kwargs["system_prompt"] = hint
        out = model.generate(audio, **kwargs)
        return (getattr(out, "text", "") or "").strip()


class Transcriber:
    """Resident transcriber backed by Qwen3-ASR."""

    def __init__(self, qwen3_model_path=None):
        qwen3_model_path = qwen3_model_path or config.QWEN3_MODEL_PATH
        if not os.path.isdir(qwen3_model_path):
            raise FileNotFoundError(f"Qwen3 model dir not found: {qwen3_model_path}")
        self._engine = _Qwen3Engine(qwen3_model_path)

    @property
    def engine_name(self):
        return self._engine.name

    def transcribe(self, audio, language=None):
        if audio is None or len(audio) == 0:
            return ""
        return self._engine.transcribe(audio, language)
