# ASR bake-off: bakeoff_v1

## 1. Word error rate on held-out accented speakers (EdAcc, 4+ words)

| model | arabic | eastern_european | native_us_uk | nigerian | spanish | **accented avg** |
|---|---|---|---|---|---|---|
| moonshine-streaming-medium | 18.7% | 26.9% | 25.0% | 31.6% | 25.7% | **25.7%** |
| moonshine-streaming-small | 19.5% | 30.2% | 27.7% | 35.5% | 26.5% | **27.9%** |
| parakeet-tdt-0.6b-v3 | 8.4% | 11.7% | 11.6% | 17.0% | 13.6% | **12.7%** |
| whisper-base | 18.0% | 23.9% | 24.4% | 37.0% | 22.5% | **25.3%** |

Clips per group: {'arabic': 150, 'eastern_european': 150, 'native_us_uk': 150, 'nigerian': 150, 'spanish': 150}. Speakers per group: {'arabic': 2, 'eastern_european': 18, 'native_us_uk': 16, 'nigerian': 5, 'spanish': 9}.

## 2. Short clips (1-4 words)

| model | arabic | eastern_european | native_us_uk | nigerian | spanish | accented avg | exact match (accented) |
|---|---|---|---|---|---|---|---|
| moonshine-streaming-medium | 60.0% | 63.1% | 66.9% | 72.7% | 74.0% | 67.5% | 26.3% |
| moonshine-streaming-small | 62.8% | 71.2% | 65.6% | 65.2% | 70.7% | 67.5% | 22.8% |
| parakeet-tdt-0.6b-v3 | 31.0% | 31.9% | 42.4% | 55.3% | 44.0% | 40.6% | 50.4% |
| whisper-base | 51.7% | 55.6% | 55.6% | 67.4% | 75.3% | 62.5% | 38.6% |

## 3. Commands (synthetic `say` voices: a parser and wake-word check, not real accents)

| model | all correct | native voices | accented voices | wake-word commands | false triggers on plain text |
|---|---|---|---|---|---|
| moonshine-streaming-medium | 45.9% | 84.2% | 37.4% | 24.7% | 0.0% |
| moonshine-streaming-small | 45.0% | 89.5% | 35.1% | 23.4% | 0.0% |
| parakeet-tdt-0.6b-v3 | 61.7% | 97.4% | 53.8% | 42.9% | 0.0% |
| whisper-base | 63.2% | 94.7% | 56.1% | 40.3% | 0.0% |

## 4. Latency (full-clip transcription, ms) and memory

| model | ~1s p50 / p99 | ~5s p50 / p99 | ~15s p50 / p99 | peak RSS | MLX peak | first call |
|---|---|---|---|---|---|---|
| moonshine-streaming-medium | 100 / 200 (n=432) | 385 / 628 (n=207) | 1159 / 1774 (n=98) | 1650 MB | 0 MB | 1.4s |
| moonshine-streaming-small | 64 / 141 (n=432) | 241 / 418 (n=207) | 737 / 1026 (n=98) | 1294 MB | 0 MB | 0.7s |
| parakeet-tdt-0.6b-v3 | 113 / 346 (n=432) | 183 / 1053 (n=207) | 472 / 2361 (n=98) | 1019 MB | 2300 MB | 2.0s |
| whisper-base | 133 / 180 (n=432) | 155 / 216 (n=207) | 241 / 365 (n=98) | 1697 MB | 676 MB | 3.0s |

Latency is offline transcription of the whole clip after it ends. A streaming runtime transcribes while the user speaks, so its commit latency would be lower. Peak RSS is the whole Python process (data included); MLX peak is GPU memory MLX allocated.

