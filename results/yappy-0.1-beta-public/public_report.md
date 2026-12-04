# Public benchmarks: yappy-0.1-beta-public

WER (lower is better) on public test sets, the Yappy Command Suite (higher is better, false triggers should be 0%), on-disk model size, model memory and transcription latency on this Mac.

| model | EdAcc | LS clean | LS other | AMI | FLEURS | **avg WER** | wake word | trailing cmds | false triggers | size | memory | ~1s p50 / p99 | ~5s p50 / p99 | ~15s p50 / p99 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| parakeet-coreml:exports/yappy-0.1-beta-coreml | 12.7% | 1.9% | 3.7% | 10.8% | 6.4% | **7.1%** | 64.9% | 74.0% | 0.0% | 468 MB | 614 MB | 43 / 63 ms | 54 / 86 ms | 87 / 180 ms |
| parakeet-tdt-0.6b-v3-coreml | 12.6% | 2.0% | 3.7% | 11.3% | 7.0% | **7.3%** | 59.7% | 59.7% | 0.0% | n/a | 776 MB | 38 / 81 ms | 51 / 112 ms | 95 / 214 ms |

### Test sets

| set | source | licence | clips | hours | speakers |
|---|---|---|---|---|---|
| EdAcc | [EdAcc dev + test, held-out accented conversational speech (4+ content words, balanced across accent groups)](https://huggingface.co/datasets/edinburghcstr/edacc) | CC BY-SA 4.0 | 750 | 1.55 | 50 |
| LS clean | [LibriSpeech test-clean (read audiobooks)](https://www.openslr.org/12) | CC BY 4.0 | 2620 | 5.40 | 40 |
| LS other | [LibriSpeech test-other (harder read audiobooks)](https://www.openslr.org/12) | CC BY 4.0 | 2939 | 5.34 | 33 |
| AMI | [AMI Meetings test, ihm (individual headset microphones), all segments](https://huggingface.co/datasets/edinburghcstr/ami) | CC BY 4.0 | 12643 | 8.68 | 16 |
| FLEURS | [FLEURS en_us test (read Wikipedia sentences)](https://huggingface.co/datasets/google/fleurs) | CC BY 4.0 | 647 | 1.77 | 350 |
| Commands | Yappy Command Suite: wake word, trailing commands and plain sentences that must stay text, synthetic macOS voices | generated locally (not distributed) | 209 | - | - |

**Normalization.** References and hypotheses both go through Whisper's English text normalizer (case, punctuation, numbers, British/American spelling and fillers such as "uh" and "mm-hmm"), then jiwer WER over all clips of a set. Clips whose reference normalizes to nothing (AMI back-channels like "Mm-hmm.") are skipped. **avg WER** is the plain mean of the set columns.

**Decoding.** WER columns use each model's default decoding. The Command Suite uses the app's decoding: English-only plus phrase boosting of "Yappy" and the command phrases, where the model supports it. Wake word = "Yappy …" commands parsed correctly; trailing cmds = commands said at the end of dictation ("… press enter"); false triggers = plain sentences with command-like words that ran an action.

**Size, memory, latency.** Size = model files on disk. Memory = physical footprint the model adds to the process, plus the memory the Neural Engine wires for CoreML models. Latency = offline transcription of a whole clip after it ends, p50 / p99 per clip-length bucket (~1s: 0.5-2 s, ~5s: 3.5-6.5 s, ~15s: 12-18 s), Python runner.
