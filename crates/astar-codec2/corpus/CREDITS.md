# Where the speech clips come from

This folder holds 15 short recordings of people reading English aloud. The
vocoder's tests and measurements play them through the encoder and decoder
and score what comes out. Ten of them sit in `tune/` and may be used while
adjusting the vocoder; the other five sit in `heldout/` and are only ever
scored, so that they give an honest check on work tuned against the first
ten.

None of the recordings were made for this project. Each one is a single
utterance taken from one of three public speech corpora, which are
collections of recorded speech published for research. A clip's file name
is the utterance's own name in its corpus, followed by `.8k.wav`.

## How the clips were changed

Every clip was changed from the corpus original: it was resampled to a
sample rate of 8000 Hz and stored as mono, 16-bit PCM WAV, because that is
the input format of the 3200 bit/s vocoder. Nothing else about the audio
was changed. The Creative Commons Attribution licence (CC BY 4.0) asks that
changes like this be stated, and this paragraph is that statement.

## The three corpora

**LJ Speech 1.1**, by Keith Ito and Linda Johnson (2017). A single speaker,
Linda Johnson, reading passages from non-fiction books; her recordings were
made for the LibriVox project. Its publisher states that the dataset "is in
the public domain in the US (and most likely other countries as well)".
Utterances are named `LJ<chapter>-<number>`.
Page: <https://keithito.com/LJ-Speech-Dataset/>

**CSTR VCTK Corpus, version 0.92**, by Junichi Yamagishi, Christophe Veaux
and Kirsten MacDonald, Centre for Speech Technology Research, University of
Edinburgh (2019), DOI [10.7488/ds/2645](https://doi.org/10.7488/ds/2645).
110 speakers of English with various accents, each reading about 400
sentences. Licence: Creative Commons Attribution 4.0 International
(CC BY 4.0), as given in the `license_text.txt` published with the corpus.
Utterances are named `p<speaker>_<sentence>_mic<n>`; `mic2` is the
recording from the second of the two microphones.
Page: <https://datashare.ed.ac.uk/handle/10283/3443>

**LibriTTS-R**, by Yuma Koizumi, Heiga Zen, Shigeki Karita, Yifan Ding,
Kohei Yatabe, Nobuyuki Morioka, Michiel Bacchiani, Yu Zhang, Wei Han and
Ankur Bapna (2023), described in "LibriTTS-R: A Restored Multi-Speaker
Text-to-Speech Corpus" (arXiv:2305.18802). It is LibriTTS, itself built from
LibriVox audiobooks, with the sound quality restored. Licence: CC BY 4.0.
Utterances are named `<speaker>_<chapter>_<paragraph>_<sentence>`. All five
clips used here are from its `dev-clean` subset.
Page: <https://www.openslr.org/141/>, paper:
<https://arxiv.org/abs/2305.18802>

## Every clip

| File | Set | Corpus | Licence | Corpus authors and link |
|---|---|---|---|---|
| `tune/2078_142845_000044_000001.8k.wav` | tune | LibriTTS-R | CC BY 4.0 | Koizumi et al., <https://www.openslr.org/141/> |
| `tune/251_137823_000031_000001.8k.wav` | tune | LibriTTS-R | CC BY 4.0 | Koizumi et al., <https://www.openslr.org/141/> |
| `tune/3000_15664_000010_000001.8k.wav` | tune | LibriTTS-R | CC BY 4.0 | Koizumi et al., <https://www.openslr.org/141/> |
| `tune/3853_163249_000098_000000.8k.wav` | tune | LibriTTS-R | CC BY 4.0 | Koizumi et al., <https://www.openslr.org/141/> |
| `tune/7976_105575_000005_000000.8k.wav` | tune | LibriTTS-R | CC BY 4.0 | Koizumi et al., <https://www.openslr.org/141/> |
| `tune/LJ017-0215.8k.wav` | tune | LJ Speech 1.1 | Public domain | Keith Ito and Linda Johnson, <https://keithito.com/LJ-Speech-Dataset/> |
| `tune/LJ035-0053.8k.wav` | tune | LJ Speech 1.1 | Public domain | Keith Ito and Linda Johnson, <https://keithito.com/LJ-Speech-Dataset/> |
| `tune/LJ042-0139.8k.wav` | tune | LJ Speech 1.1 | Public domain | Keith Ito and Linda Johnson, <https://keithito.com/LJ-Speech-Dataset/> |
| `tune/p297_028_mic2.8k.wav` | tune | CSTR VCTK 0.92 | CC BY 4.0 | Yamagishi, Veaux and MacDonald, <https://datashare.ed.ac.uk/handle/10283/3443> |
| `tune/p316_279_mic2.8k.wav` | tune | CSTR VCTK 0.92 | CC BY 4.0 | Yamagishi, Veaux and MacDonald, <https://datashare.ed.ac.uk/handle/10283/3443> |
| `heldout/LJ007-0169.8k.wav` | heldout | LJ Speech 1.1 | Public domain | Keith Ito and Linda Johnson, <https://keithito.com/LJ-Speech-Dataset/> |
| `heldout/LJ008-0071.8k.wav` | heldout | LJ Speech 1.1 | Public domain | Keith Ito and Linda Johnson, <https://keithito.com/LJ-Speech-Dataset/> |
| `heldout/p271_397_mic2.8k.wav` | heldout | CSTR VCTK 0.92 | CC BY 4.0 | Yamagishi, Veaux and MacDonald, <https://datashare.ed.ac.uk/handle/10283/3443> |
| `heldout/p308_340_mic2.8k.wav` | heldout | CSTR VCTK 0.92 | CC BY 4.0 | Yamagishi, Veaux and MacDonald, <https://datashare.ed.ac.uk/handle/10283/3443> |
| `heldout/p317_197_mic2.8k.wav` | heldout | CSTR VCTK 0.92 | CC BY 4.0 | Yamagishi, Veaux and MacDonald, <https://datashare.ed.ac.uk/handle/10283/3443> |

## How each clip's source was checked

Each name was looked up in its corpus on 2026-12-17:

- The five VCTK clips appear in the file list of the published
  `VCTK-Corpus-0.92.zip` on DataShare, as
  `wav48_silence_trimmed/p<speaker>/<name>.flac`.
- The five LibriTTS-R clips appear, with their transcripts, in the `dev.clean`
  split of the Hugging Face copy of the corpus
  (<https://huggingface.co/datasets/mythicinfinity/libritts_r>).
- The five LJ Speech clips appear, with their transcripts, in a Hugging Face
  copy of LJ Speech 1.1
  (<https://huggingface.co/datasets/badayvedat/LJSpeech-1.1>).

The licences were read from each corpus's own page listed above; for VCTK,
from the licence file published with it,
<https://datashare.ed.ac.uk/server/api/core/bitstreams/956a1688-0b59-428c-8a2f-10837433dde3/content>.
