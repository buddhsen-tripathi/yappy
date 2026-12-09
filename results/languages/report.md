# Other languages: FLEURS test, per language

Word error rate (lower is better) on the first 60 clips of each language's FLEURS test split, decoded the way the app runs when the user adds that language next to English: the English-only filter with that language's letters allowed (`src/yappy/languages.py`). Whisper's basic text normalizer on both sides. `uv run python -m yappy.evalsets.languages_bench --model <model> --limit 60`.

The app offers a language when yappy-0.1-beta gets under 15% of its words wrong.

| language | base (parakeet-tdt-0.6b-v3-coreml) | yappy-0.1-beta | offered |
|---|---|---|---|
| Italian | 2.2% | 2.4% | yes |
| Spanish | 3.9% | 4.3% | yes |
| French | 5.2% | 4.4% | yes |
| Portuguese | 4.9% | 4.6% | yes |
| German | 5.2% | 5.5% | yes |
| Ukrainian | 7.6% | 6.6% | yes |
| Russian | 7.2% | 6.8% | yes |
| Dutch | 8.2% | 8.7% | yes |
| Slovak | 9.6% | 9.8% | yes |
| Polish | 9.1% | 10.3% | yes |
| Bulgarian | 11.8% | 12.0% | yes |
| Croatian | 13.4% | 12.6% | yes |
| Finnish | 13.6% | 14.0% | yes |
| Romanian | 13.4% | 15.3% | no |
| Swedish | 18.1% | 16.3% | no |
| Czech | 12.8% | 16.5% | no |
| Hungarian | 16.8% | 17.6% | no |
| Estonian | 17.5% | 18.1% | no |
| Danish | 19.1% | 19.4% | no |
| Maltese | 25.4% | 23.5% | no |
| Lithuanian | 24.0% | 25.6% | no |
| Latvian | 23.3% | 26.8% | no |
| Slovenian | 25.7% | 37.3% | no |
| Greek | 37.2% | 40.8% | no |
