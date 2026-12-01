# ASR bake-off: export_check_base

## 1. Word error rate on held-out accented speakers (EdAcc, 4+ words)

| model | arabic | eastern_european | native_us_uk | nigerian | spanish | **accented avg** |
|---|---|---|---|---|---|---|
| parakeet-coreml:exports/base-coreml | 8.7% | 12.1% | 10.9% | 17.7% | 13.7% | **13.1%** |

Clips per group: {'arabic': 150, 'eastern_european': 150, 'native_us_uk': 150, 'nigerian': 150, 'spanish': 150}. Speakers per group: {'arabic': 2, 'eastern_european': 18, 'native_us_uk': 16, 'nigerian': 5, 'spanish': 9}.

## 2. Short clips (1-4 words)

| model | arabic | eastern_european | native_us_uk | nigerian | spanish | accented avg | exact match (accented) |
|---|---|---|---|---|---|---|---|
| parakeet-coreml:exports/base-coreml | 33.1% | 32.5% | 39.1% | 59.8% | 34.0% | 39.9% | 51.3% |

## 3. Commands (synthetic `say` voices: a parser and wake-word check, not real accents)

| model | boost | all correct | native voices | accented voices | "Yappy …" commands | "Yappy …" (accented voices) | false triggers on plain text |
|---|---|---|---|---|---|---|---|
| parakeet-coreml:exports/base-coreml | off | 61.7% | 100.0% | 53.2% | 41.6% | 28.6% | 0.0% |
| parakeet-coreml:exports/base-coreml | English-only | 63.2% | 100.0% | 55.0% | 41.6% | 28.6% | 0.0% |
| parakeet-coreml:exports/base-coreml | **English-only + phrases** | 70.3% | 100.0% | 63.7% | 58.4% | 49.2% | 0.0% |

English-only = decoding-time penalty (-8.0 per character) on non-ASCII output, so the multilingual model can't switch language. Phrases = decoding-time boosting of "Yappy" (+15) and the command phrases (+3). Both live in `yappy/boosting.py`.

## 4. Latency (full-clip transcription, ms) and memory

| model | ~1s p50 / p99 | ~5s p50 / p99 | ~15s p50 / p99 | **model memory (est.)** | process | Neural Engine wired | first call |
|---|---|---|---|---|---|---|---|
| parakeet-coreml:exports/base-coreml | 42 / 53 (n=432) | 54 / 67 (n=207) | 87 / 149 (n=98) | **731 MB** | +62 MB | +669 MB | 10.2s |

Latency: offline transcription of the whole clip after it ends; streaming would commit sooner. The CoreML runner decodes in Python, so a Swift decoder loop would be faster still.
Model memory = physical footprint the model adds to the process (macOS's "Memory" column) + for CoreML, the kernel-wired memory the Neural Engine takes when the model loads (not charged to the process; measured system-wide, so it carries a little noise). Not included: the Python runtime itself (264 MB, mostly torch pulled in by coremltools), which a Swift app does not carry.

