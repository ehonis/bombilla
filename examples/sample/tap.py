"""A short tap, made from nothing: python3 tap.py out.wav params.json"""
import json
import math
import random
import struct
import sys
import wave

out, params = sys.argv[1], json.load(open(sys.argv[2]))
rate, noise = 48000, random.Random(1)
frames = bytearray()
for i in range(int(rate * 0.35)):
    t = i / rate
    body = math.sin(2 * math.pi * params["pitch"] * t * (1 + 0.6 * math.exp(-t * 60))) * math.exp(-t * 22)
    click = noise.uniform(-1, 1) * math.exp(-t * 320) * params["click"]
    v = max(-1, min(1, 0.7 * body + click))
    frames += struct.pack("<hh", *(int(v * 32000),) * 2)
with wave.open(out, "wb") as w:
    w.setnchannels(2)
    w.setsampwidth(2)
    w.setframerate(rate)
    w.writeframes(bytes(frames))
