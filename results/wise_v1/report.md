# ASR bake-off: wise_v1

## 1. Word error rate on held-out accented speakers (EdAcc, 4+ words)

| model | arabic | eastern_european | native_us_uk | nigerian | spanish | **accented avg** |
|---|---|---|---|---|---|---|
| parakeet-coreml:exports/tier1_v1-coreml | 8.3% | 12.7% | 12.2% | 16.3% | 13.3% | **12.6%** |
| parakeet-coreml:exports/tier1_v1_a0.5-coreml | 8.4% | 12.1% | 10.8% | 15.5% | 13.0% | **12.3%** |
| parakeet-coreml:exports/tier1_v1_a0.7-coreml | 8.2% | 12.2% | 11.1% | 16.1% | 12.4% | **12.2%** |
| parakeet-tdt-0.6b-v3-coreml | 8.6% | 12.2% | 10.9% | 17.4% | 13.8% | **13.0%** |

Clips per group: {'arabic': 150, 'eastern_european': 150, 'native_us_uk': 150, 'nigerian': 150, 'spanish': 150}. Speakers per group: {'arabic': 2, 'eastern_european': 18, 'native_us_uk': 16, 'nigerian': 5, 'spanish': 9}.

## 1b. Expanded held-out eval (Tier-1 manifests: speakers never trained on)

| model | arabic | eastern_european | nigerian | spanish | avg |
|---|---|---|---|---|---|
| parakeet-coreml:exports/tier1_v1-coreml | 4.3% | 6.8% | 14.8% | 3.6% | 7.4% |
| parakeet-coreml:exports/tier1_v1_a0.5-coreml | 4.3% | 7.8% | 18.9% | 3.6% | 8.7% |
| parakeet-coreml:exports/tier1_v1_a0.7-coreml | 4.2% | 7.1% | 15.7% | 3.6% | 7.6% |
| parakeet-tdt-0.6b-v3-coreml | 5.2% | 12.0% | 30.2% | 4.3% | 12.9% |

Speakers per group: {'arabic': 19, 'eastern_european': 111, 'nigerian': 87, 'spanish': 45}. Sources: {'arabic': ['l2arctic', 'saa'], 'eastern_european': ['saa', 'voxpopuli'], 'nigerian': ['afrispeech', 'saa'], 'spanish': ['l2arctic', 'saa', 'voxpopuli']}.

## 2. Short clips (1-4 words)

| model | arabic | eastern_european | native_us_uk | nigerian | spanish | accented avg | exact match (accented) |
|---|---|---|---|---|---|---|---|
| parakeet-coreml:exports/tier1_v1-coreml | 27.6% | 31.2% | 34.4% | 47.0% | 39.3% | 36.3% | 50.9% |
| parakeet-coreml:exports/tier1_v1_a0.5-coreml | 26.9% | 29.4% | 35.8% | 50.8% | 35.3% | 35.6% | 53.5% |
| parakeet-coreml:exports/tier1_v1_a0.7-coreml | 29.0% | 31.2% | 35.1% | 52.3% | 36.7% | 37.3% | 51.8% |
| parakeet-tdt-0.6b-v3-coreml | 28.3% | 33.8% | 40.4% | 59.1% | 38.0% | 39.8% | 53.1% |

## 3. Commands (synthetic `say` voices: a parser and wake-word check, not real accents)

| model | boost | all correct | native voices | accented voices | "Yappy …" commands | "Yappy …" (accented voices) | false triggers on plain text |
|---|---|---|---|---|---|---|---|
| parakeet-coreml:exports/tier1_v1-coreml | off | 89.0% | 100.0% | 86.5% | 80.5% | 76.2% | 0.0% |
| parakeet-coreml:exports/tier1_v1-coreml | English-only | 89.0% | 100.0% | 86.5% | 80.5% | 76.2% | 0.0% |
| parakeet-coreml:exports/tier1_v1-coreml | **English-only + phrases** | 90.0% | 100.0% | 87.7% | 79.2% | 74.6% | 0.0% |
| parakeet-coreml:exports/tier1_v1_a0.5-coreml | off | 71.8% | 100.0% | 65.5% | 57.1% | 47.6% | 0.0% |
| parakeet-coreml:exports/tier1_v1_a0.5-coreml | English-only | 71.8% | 100.0% | 65.5% | 57.1% | 47.6% | 0.0% |
| parakeet-coreml:exports/tier1_v1_a0.5-coreml | **English-only + phrases** | 74.2% | 100.0% | 68.4% | 58.4% | 49.2% | 0.0% |
| parakeet-coreml:exports/tier1_v1_a0.7-coreml | off | 78.5% | 100.0% | 73.7% | 64.9% | 57.1% | 0.0% |
| parakeet-coreml:exports/tier1_v1_a0.7-coreml | English-only | 78.9% | 100.0% | 74.3% | 64.9% | 57.1% | 0.0% |
| parakeet-coreml:exports/tier1_v1_a0.7-coreml | **English-only + phrases** | 81.8% | 100.0% | 77.8% | 67.5% | 60.3% | 0.0% |
| parakeet-tdt-0.6b-v3-coreml | off | 62.7% | 100.0% | 54.4% | 42.9% | 30.2% | 0.0% |
| parakeet-tdt-0.6b-v3-coreml | English-only | 64.1% | 100.0% | 56.1% | 42.9% | 30.2% | 0.0% |
| parakeet-tdt-0.6b-v3-coreml | **English-only + phrases** | 70.3% | 100.0% | 63.7% | 59.7% | 50.8% | 0.0% |

English-only = decoding-time penalty (-8.0 per character) on non-ASCII output, so the multilingual model can't switch language. Phrases = decoding-time boosting of "Yappy" (+15) and the command phrases (+3). Both live in `yappy/boosting.py`.

parakeet-coreml:exports/tier1_v1-coreml ships its own decoding profile (`decoding.json`): "Yappy" +0, command phrases +3. Its "English-only" row is the same model with no phrase boost at all.

parakeet-coreml:exports/tier1_v1_a0.5-coreml ships its own decoding profile (`decoding.json`): "Yappy" +0, command phrases +3. Its "English-only" row is the same model with no phrase boost at all.

parakeet-coreml:exports/tier1_v1_a0.7-coreml ships its own decoding profile (`decoding.json`): "Yappy" +0, command phrases +3. Its "English-only" row is the same model with no phrase boost at all.

## 3b. Dictation WER with the shipping decoding (English-only + phrases) always on

| model | accented avg (off) | accented avg (on) | short-clip avg (off) | short-clip avg (on) | phantom "yappy" in dictation (off → on) |
|---|---|---|---|---|---|
| parakeet-coreml:exports/tier1_v1-coreml | 12.6% | 12.7% | 36.3% | 36.6% | 0 → 0 of 1038 clips |
| parakeet-coreml:exports/tier1_v1_a0.5-coreml | 12.3% | 12.2% | 35.6% | 35.6% | 0 → 0 of 1038 clips |
| parakeet-coreml:exports/tier1_v1_a0.7-coreml | 12.2% | 12.2% | 37.3% | 37.1% | 0 → 0 of 1038 clips |
| parakeet-tdt-0.6b-v3-coreml | 13.0% | 13.1% | 39.8% | 39.6% | 0 → 0 of 1038 clips |

## 4. Latency (full-clip transcription, ms) and memory

| model | ~1s p50 / p99 | ~5s p50 / p99 | ~15s p50 / p99 | **model memory (est.)** | process | Neural Engine wired | first call |
|---|---|---|---|---|---|---|---|
| parakeet-coreml:exports/tier1_v1-coreml | 42 / 54 (n=432) | 53 / 87 (n=207) | 87 / 143 (n=98) | **722 MB** | +62 MB | +660 MB | 13.0s |
| parakeet-coreml:exports/tier1_v1_a0.5-coreml | 41 / 48 (n=432) | 52 / 66 (n=207) | 87 / 170 (n=98) | **444 MB** | +63 MB | +382 MB | 15.0s |
| parakeet-coreml:exports/tier1_v1_a0.7-coreml | 43 / 56 (n=432) | 54 / 78 (n=207) | 91 / 164 (n=98) | **671 MB** | +63 MB | +608 MB | 17.1s |
| parakeet-tdt-0.6b-v3-coreml | 35 / 44 (n=432) | 45 / 59 (n=207) | 76 / 132 (n=98) | **725 MB** | +65 MB | +659 MB | 10.9s |

Latency: offline transcription of the whole clip after it ends; streaming would commit sooner. The CoreML runner decodes in Python, so a Swift decoder loop would be faster still.
Model memory = physical footprint the model adds to the process (macOS's "Memory" column) + for CoreML, the kernel-wired memory the Neural Engine takes when the model loads (not charged to the process; measured system-wide, so it carries a little noise). Not included: the Python runtime itself (264 MB, mostly torch pulled in by coremltools), which a Swift app does not carry.

