# ASR bake-off: bakeoff_v3

## 1. Word error rate on held-out accented speakers (EdAcc, 4+ words)

| model | arabic | eastern_european | native_us_uk | nigerian | spanish | **accented avg** |
|---|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3-coreml | 8.6% | 12.2% | 10.9% | 17.4% | 13.8% | **13.0%** |

Clips per group: {'arabic': 150, 'eastern_european': 150, 'native_us_uk': 150, 'nigerian': 150, 'spanish': 150}. Speakers per group: {'arabic': 2, 'eastern_european': 18, 'native_us_uk': 16, 'nigerian': 5, 'spanish': 9}.

## 2. Short clips (1-4 words)

| model | arabic | eastern_european | native_us_uk | nigerian | spanish | accented avg | exact match (accented) |
|---|---|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3-coreml | 28.3% | 33.8% | 40.4% | 59.1% | 38.0% | 39.8% | 53.1% |

## 3. Commands (synthetic `say` voices: a parser and wake-word check, not real accents)

| model | boost | all correct | native voices | accented voices | "Yappy …" commands | "Yappy …" (accented voices) | false triggers on plain text |
|---|---|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3-coreml | off | 62.7% | 100.0% | 54.4% | 42.9% | 30.2% | 0.0% |
| parakeet-tdt-0.6b-v3-coreml | English-only | 64.1% | 100.0% | 56.1% | 42.9% | 30.2% | 0.0% |
| parakeet-tdt-0.6b-v3-coreml | **English-only + phrases** | 70.3% | 100.0% | 63.7% | 59.7% | 50.8% | 0.0% |

English-only = decoding-time penalty (-8.0 per character) on non-ASCII output, so the multilingual model can't switch language. Phrases = decoding-time boosting of "Yappy" (+15) and the command phrases (+3). Both live in `yappy/boosting.py`.

## 3b. Dictation WER with the shipping decoding (English-only + phrases) always on

| model | accented avg (off) | accented avg (on) | short-clip avg (off) | short-clip avg (on) | phantom "yappy" in dictation (off → on) |
|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3-coreml | 13.0% | 13.1% | 39.8% | 39.6% | 0 → 0 of 1038 clips |

## 4. Latency (full-clip transcription, ms) and memory

| model | ~1s p50 / p99 | ~5s p50 / p99 | ~15s p50 / p99 | **model memory (est.)** | process | Neural Engine wired | first call |
|---|---|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3-coreml | 36 / 45 (n=432) | 45 / 63 (n=207) | 77 / 134 (n=98) | **693 MB** | +66 MB | +627 MB | 10.2s |

Latency: offline transcription of the whole clip after it ends; streaming would commit sooner. The CoreML runner decodes in Python, so a Swift decoder loop would be faster still.
Model memory = physical footprint the model adds to the process (macOS's "Memory" column) + for CoreML, the kernel-wired memory the Neural Engine takes when the model loads (not charged to the process; measured system-wide, so it carries a little noise). Not included: the Python runtime itself (264 MB, mostly torch pulled in by coremltools), which a Swift app does not carry.

