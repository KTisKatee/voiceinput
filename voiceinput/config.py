import os

# Qwen3-ASR (MLX 8bit) local model dir, shipped in the repo under models/
_DEFAULT_QWEN3_MODEL_PATH = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "models", "Qwen3-ASR-1.7B-MLX-8bit",
)
QWEN3_MODEL_PATH = os.environ.get("VOICEINPUT_MODEL_DIR") or _DEFAULT_QWEN3_MODEL_PATH

SAMPLE_RATE = 16000        # Qwen3-ASR expects 16kHz

# Transcription languages the app cycles through. The app sends one with each
# request; the first entry is used when a request has none.
LANGUAGES = ["zh", "en", "sv"]
DEFAULT_LANGUAGE = LANGUAGES[0]

# Hotword hint fed to Qwen3-ASR as context: bias toward your frequent
# jargon / names / brands so it stops mishearing them. Add plain words,
# one per entry. Keep it to a few dozen — too long crowds out the audio.
VOCABULARY = [
    # "SomeBrand", "SomePersonName",
]
