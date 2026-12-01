# ASR bake-off: bakeoff_v2

## 1. Word error rate on held-out accented speakers (EdAcc, 4+ words)

| model | arabic | eastern_european | native_us_uk | nigerian | spanish | **accented avg** |
|---|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3-coreml-6bit | 9.4% | 12.5% | 11.7% | 18.2% | 14.7% | **13.7%** |
| parakeet-tdt-0.6b-v3-coreml-int4 | 13.5% | 21.9% | 25.0% | 34.8% | 20.6% | **22.7%** |
| parakeet-tdt-0.6b-v3-coreml | 8.6% | 12.2% | 10.9% | 17.4% | 13.8% | **13.0%** |
| parakeet-tdt-0.6b-v3 | 8.4% | 11.7% | 11.6% | 17.0% | 13.6% | **12.7%** |

Clips per group: {'arabic': 150, 'eastern_european': 150, 'native_us_uk': 150, 'nigerian': 150, 'spanish': 150}. Speakers per group: {'arabic': 2, 'eastern_european': 18, 'native_us_uk': 16, 'nigerian': 5, 'spanish': 9}.

## 2. Short clips (1-4 words)

| model | arabic | eastern_european | native_us_uk | nigerian | spanish | accented avg | exact match (accented) |
|---|---|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3-coreml-6bit | 32.4% | 33.1% | 40.4% | 56.1% | 40.0% | 40.4% | 50.4% |
| parakeet-tdt-0.6b-v3-coreml-int4 | 48.3% | 43.1% | 45.0% | 61.4% | 60.0% | 53.2% | 39.0% |
| parakeet-tdt-0.6b-v3-coreml | 28.3% | 33.8% | 40.4% | 59.1% | 38.0% | 39.8% | 53.1% |
| parakeet-tdt-0.6b-v3 | 31.0% | 31.9% | 42.4% | 55.3% | 44.0% | 40.6% | 50.4% |

## 3. Commands (synthetic `say` voices: a parser and wake-word check, not real accents)

| model | boost | all correct | native voices | accented voices | "Yappy …" commands | "Yappy …" (accented voices) | false triggers on plain text |
|---|---|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3-coreml-6bit | off | 61.2% | 100.0% | 52.6% | 41.6% | 28.6% | 0.0% |
| parakeet-tdt-0.6b-v3-coreml-6bit | English-only | 62.2% | 100.0% | 53.8% | 41.6% | 28.6% | 0.0% |
| parakeet-tdt-0.6b-v3-coreml-6bit | **English-only + phrases** | 71.3% | 100.0% | 64.9% | 61.0% | 52.4% | 0.0% |
| parakeet-tdt-0.6b-v3-coreml-int4 | off | 56.9% | 97.4% | 48.0% | 31.2% | 17.5% | 0.0% |
| parakeet-tdt-0.6b-v3-coreml-int4 | English-only | 56.9% | 97.4% | 48.0% | 31.2% | 17.5% | 0.0% |
| parakeet-tdt-0.6b-v3-coreml-int4 | **English-only + phrases** | 63.6% | 100.0% | 55.6% | 55.8% | 46.0% | 3.6% |
| parakeet-tdt-0.6b-v3-coreml | off | 62.7% | 100.0% | 54.4% | 42.9% | 30.2% | 0.0% |
| parakeet-tdt-0.6b-v3-coreml | English-only | 64.1% | 100.0% | 56.1% | 42.9% | 30.2% | 0.0% |
| parakeet-tdt-0.6b-v3-coreml | **English-only + phrases** | 70.3% | 100.0% | 63.7% | 59.7% | 50.8% | 0.0% |
| parakeet-tdt-0.6b-v3 | off | 61.7% | 97.4% | 53.8% | 42.9% | 31.7% | 0.0% |
| parakeet-tdt-0.6b-v3 | English-only | 62.2% | 97.4% | 54.4% | 42.9% | 31.7% | 0.0% |

English-only = decoding-time penalty (-8.0 per character) on non-ASCII output, so the multilingual model can't switch language. Phrases = decoding-time boosting of "Yappy" (+15) and the command phrases (+3). Both live in `yappy/boosting.py`.

No phrase boosting for parakeet-tdt-0.6b-v3: parakeet-mlx's beam decoder adds the boost to the whole vocabulary and floods the output with "yappy". Boosting ships on the CoreML runner, which only re-ranks the joint's top-64 tokens.

## 3b. Dictation WER with the shipping decoding (English-only + phrases) always on

| model | accented avg (off) | accented avg (on) | short-clip avg (off) | short-clip avg (on) | phantom "yappy" in dictation (off → on) |
|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3-coreml-6bit | 13.7% | 15.0% | 40.4% | 40.7% | 0 → 9 of 1038 clips |
| parakeet-tdt-0.6b-v3-coreml-int4 | 22.7% | 26.7% | 53.2% | 56.3% | 0 → 27 of 1038 clips |
| parakeet-tdt-0.6b-v3-coreml | 13.0% | 14.0% | 39.8% | 40.3% | 0 → 6 of 1038 clips |

## 4. Latency (full-clip transcription, ms) and memory

| model | ~1s p50 / p99 | ~5s p50 / p99 | ~15s p50 / p99 | **model memory (est.)** | process | Neural Engine wired | first call |
|---|---|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3-coreml-6bit | 36 / 46 (n=432) | 45 / 58 (n=207) | 75 / 159 (n=98) | **575 MB** | +34 MB | +541 MB | 0.5s |
| parakeet-tdt-0.6b-v3-coreml-int4 | 36 / 45 (n=432) | 46 / 65 (n=207) | 79 / 138 (n=98) | **375 MB** | +35 MB | +340 MB | 0.5s |
| parakeet-tdt-0.6b-v3-coreml | 35 / 46 (n=432) | 45 / 58 (n=207) | 75 / 132 (n=98) | **698 MB** | +36 MB | +662 MB | 0.5s |
| parakeet-tdt-0.6b-v3 | 109 / 206 (n=432) | 181 / 957 (n=207) | 448 / 1930 (n=98) | **2609 MB** | +2609 MB | n/a (in process) | 1.5s |

Latency: offline transcription of the whole clip after it ends; streaming would commit sooner. The CoreML runner decodes in Python, so a Swift decoder loop would be faster still.
Model memory = physical footprint the model adds to the process (macOS's "Memory" column) + for CoreML, the kernel-wired memory the Neural Engine takes when the model loads (not charged to the process; measured system-wide, so it carries a little noise). Not included: the Python runtime itself (264 MB, mostly torch pulled in by coremltools), which a Swift app does not carry.

