"""Audio format and utterance boundaries for live transcription."""

SAMPLE_RATE = 24000
FRAME_BYTES = 4800
SILENCE_FRAMES = 6
MAX_TURN_FRAMES = 150


def quiet_frame(pcm: bytes) -> bool:
    if len(pcm) != FRAME_BYTES:
        raise ValueError
    samples = memoryview(pcm).cast("h")
    return sum(x * x for x in samples) < 180**2 * len(samples)
