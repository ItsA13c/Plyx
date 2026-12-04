#!/usr/bin/env python3
"""
PrismPlay menu sound generator — v3, simple clicks.

Just clicks: a few milliseconds of filtered noise transient with a fast
exponential decay, plus (optionally) a single low resonance for a bit of
body. Dry, short, and quiet. No melodies, no air sweeps, no reverb.

The five sounds differ only in click weight and tone:

  menu_move     light crisp tick
  menu_confirm  full click with a touch of low body
  menu_back    softer, lower click
  menu_filter   light airy click
  menu_deny     low dull knock

Outputs (16-bit mono 44.1 kHz WAV) into this folder:
  menu_move.wav, menu_confirm.wav, menu_back.wav, menu_filter.wav,
  menu_deny.wav, preview_all.wav (all five in order, 450 ms apart)
"""

import numpy as np
import wave
import os

SR = 44100
OUT_DIR = os.path.dirname(os.path.abspath(__file__))


def save_wav(name: str, data: np.ndarray):
    path = os.path.join(OUT_DIR, name)
    pcm = (np.clip(data, -1.0, 1.0) * 32767.0).astype(np.int16)
    with wave.open(path, "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(SR)
        f.writeframes(pcm.tobytes())
    dur = len(data) / SR * 1000
    peak_db = 20 * np.log10(max(np.abs(data).max(), 1e-9))
    print(f"  {name:<18} {dur:6.1f} ms   peak {peak_db:6.1f} dBFS")


def env_exp(n: int, attack_ms: float, tau_ms: float) -> np.ndarray:
    """Linear attack into exponential decay, unity peak."""
    t = np.arange(n) / SR
    attack = max(1, int(attack_ms / 1000 * SR))
    e = np.exp(-t / (tau_ms / 1000))
    e[:attack] *= np.linspace(0, 1, attack, endpoint=False)
    return e


def fade_edges(x: np.ndarray, ms: float = 1.5) -> np.ndarray:
    n = int(ms / 1000 * SR)
    if n > 0 and len(x) > 2 * n:
        ramp = np.linspace(0, 1, n, endpoint=False)
        x[:n] *= ramp
        x[-n:] *= ramp[::-1]
    return x


def normalize(x: np.ndarray, peak: float) -> np.ndarray:
    x = x - np.mean(x)
    m = np.abs(x).max()
    return x * (peak / m) if m > 0 else x


def one_pole_lowpass(x: np.ndarray, cutoff_hz: float) -> np.ndarray:
    """Simple one-pole lowpass to take the harsh fizz off the transient."""
    a = np.exp(-2.0 * np.pi * cutoff_hz / SR)
    out = np.empty_like(x)
    y = 0.0
    for i, xi in enumerate(x):
        y = (1.0 - a) * xi + a * y
        out[i] = y
    return out


def click(burst_ms: float, tau_ms: float, body_hz: float, body_gain: float,
          body_tau_ms: float, lowpass_hz: float, dur_ms: float,
          peak: float, seed: int) -> np.ndarray:
    """One click = short noise transient (fast decay, lowpassed) plus an
    optional single low sine body underneath for weight."""
    n = int(dur_ms / 1000 * SR)
    nb = max(2, int(burst_ms / 1000 * SR))
    rng = np.random.default_rng(seed)
    burst = np.zeros(n)
    burst[:nb] = rng.standard_normal(nb) * np.hanning(2 * nb)[:nb]
    transient = one_pole_lowpass(burst, lowpass_hz) * env_exp(n, 0.3, tau_ms)
    if body_gain > 0:
        t = np.arange(n) / SR
        body = np.sin(2 * np.pi * body_hz * t) * env_exp(n, 0.5, body_tau_ms) * body_gain
    else:
        body = 0.0
    return normalize(fade_edges(transient + body), peak)


def make_preview(sounds: dict) -> np.ndarray:
    gap = np.zeros(int(0.45 * SR))
    parts = []
    for name in ("menu_move", "menu_confirm", "menu_back", "menu_filter", "menu_deny"):
        parts.append(sounds[name])
        parts.append(gap)
    return np.concatenate(parts)


def main():
    print("Generating PrismPlay menu sounds (v3, simple clicks)...")
    sounds = {
        # light crisp tick
        "menu_move": click(burst_ms=1.5, tau_ms=9, body_hz=900, body_gain=0.0,
                           body_tau_ms=0, lowpass_hz=6000, dur_ms=45,
                           peak=0.25, seed=11),
        # full click with a touch of low body
        "menu_confirm": click(burst_ms=2.5, tau_ms=16, body_hz=340, body_gain=0.30,
                              body_tau_ms=28, lowpass_hz=4500, dur_ms=80,
                              peak=0.35, seed=12),
        # softer, lower click
        "menu_back": click(burst_ms=2.5, tau_ms=14, body_hz=240, body_gain=0.30,
                           body_tau_ms=24, lowpass_hz=3200, dur_ms=75,
                           peak=0.28, seed=13),
        # light airy click
        "menu_filter": click(burst_ms=1.5, tau_ms=11, body_hz=0, body_gain=0.0,
                             body_tau_ms=0, lowpass_hz=7000, dur_ms=50,
                             peak=0.22, seed=14),
        # low dull knock
        "menu_deny": click(burst_ms=4, tau_ms=20, body_hz=170, body_gain=0.55,
                           body_tau_ms=40, lowpass_hz=1800, dur_ms=110,
                           peak=0.32, seed=15),
    }
    for name, data in sounds.items():
        save_wav(f"{name}.wav", data)
    save_wav("preview_all.wav", make_preview(sounds))
    print("Done.")


if __name__ == "__main__":
    main()
