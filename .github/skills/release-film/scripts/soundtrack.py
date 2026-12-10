#!/usr/bin/env python3
"""Synthesize the film's pulse and scene cues without external audio samples."""
from array import array
import json
from math import exp, sin, tau
from pathlib import Path
from random import Random
import sys
import wave


RATE = 48000


def render(board, output):
    duration = board["duration"]
    samples = round(duration * RATE)
    left = array("f", [0]) * samples
    right = array("f", [0]) * samples
    noise = Random(1200)

    def place(start, length, level, pan, voice):
        offset = round(start * RATE)
        limit = min(round(length * RATE), samples - offset)
        for i in range(limit):
            t = i / RATE
            envelope = min(1, t / .009, (limit - i) / (.018 * RATE))
            value = level * envelope * voice(t)
            left[offset + i] += value * (1 - pan * .42)
            right[offset + i] += value * (1 + pan * .42)

    def note(hz, decay):
        return lambda t: exp(-decay * t) * (
            sin(tau * hz * t) + .22 * sin(tau * hz * 2 * t) + .12 * sin(tau * hz * 3 * t)
        )

    def kick(t):
        return exp(-18 * t) * sin(tau * (51 * t + 3.1 * (1 - exp(-26 * t))))

    def click(t):
        return exp(-41 * t) * (.45 * sin(tau * 2190 * t) + .32 * (noise.random() * 2 - 1))

    beat = 60 / board["tempo"]
    bass = (73.42, 73.42, 55, 65.41)
    plucks = (293.66, 440, 349.23, 523.25, 587.33, 440, 349.23, 261.63)
    for step in range(int((duration - .75) / beat)):
        start = step * beat
        measure = (step // 4) % len(bass)
        if step % 4 in (0, 2):
            place(start, .3, .26, 0, kick)
            place(start, .5, .14, 0, note(bass[measure], 6))
        else:
            place(start, .12, .12, -.22, click)
        place(start + beat / 2, .08, .09, .35, click)
        place(start + beat / 2, .55, .085, .28 * (-1) ** step, note(plucks[step % len(plucks)], 8))

    for scene in board["scenes"]:
        for index, cue in enumerate(scene.get("cues", [])):
            start = scene["start"] + cue
            place(start, .28, .17 if index == 0 else .13, 0, kick)
            place(start + .035, .32, .12, .30, note(587.33 if index else 293.66, 10))
        if scene["start"]:
            place(scene["start"] - .16, .23, .09, -.26, lambda t: (t / .23) * click(.23 - t))

    peak = max(max(map(abs, left)), max(map(abs, right)))
    gain = .82 / peak
    pcm = array("h")
    for i, (l, r) in enumerate(zip(left, right)):
        remaining = duration - i / RATE
        fade = min(1, remaining / .8)
        pcm.extend((round(l * gain * fade * 32767), round(r * gain * fade * 32767)))
    if sys.byteorder != "little":
        pcm.byteswap()
    with wave.open(str(output), "wb") as wav:
        wav.setparams((2, 2, RATE, 0, "NONE", "not compressed"))
        wav.writeframes(pcm.tobytes())


if __name__ == "__main__":
    render(json.loads(Path(sys.argv[1]).read_text()), Path(sys.argv[2]))
