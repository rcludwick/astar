# astar-speech

The speech helper: a small program with Whisper inside. It reads the audio of
one over (one radio transmission) on stdin and answers on stdout with the text
it heard.

It is a program of its own because Whisper is C++ and needs gigabytes of
memory. If it crashes, only the helper ends, and the program that started it
goes on. You don't run it by hand: `astar_transcript::Helper` starts it, asks
it and stops it. `crates/astar-transcript/src/wire.rs` describes the messages.

No shipped build of astar includes it yet.

## Building it

Whisper is behind the feature `whisper`, which is off by default, so a plain
`cargo build --workspace` compiles no C++ and doesn't build this program. To
build it you need `cmake` and `clang`, on macOS or Linux:

```
cargo build --release -p astar-speech --features whisper
```

On a Mac it uses the GPU. `just speech-build-check` lints it and runs its
tests.

Neither `just ci` nor the CI runner compiles this crate's Whisper code, so run
`just speech-build-check` after touching `astar-transcript` or `astar-speech`.
The tests that need real models return early, and still count as passed, unless
`ASTAR_SPEECH_MODELS` names the models folder.

## What it does with an over

1. If it was asked to, it checks for speech with Silero, a small and fast
   model. An over with no speech in it stops here, because Whisper tends to
   make up words for noise.
2. It loads the Whisper model the question names, unless that is the one
   already in memory. It keeps one at a time.
3. Whisper turns the audio into text, and the helper answers with each stretch
   of text and its times.

An over it can't do, because a model file is missing for example, gets an
error for an answer, and the helper stays up.

The helper loads only the models astar knows, the ones listed in
`crates/astar-transcript/src/models.rs`. Before Whisper or Silero sees a file,
the helper compares its size with the sizes in that list. A file that is cut
short, that is some other model, or that is Silero's where Whisper's belongs
(or the other way round) gets an error that names it.

The size is all the helper compares. It doesn't notice a file of the right size
with wrong contents, and such a file could crash it. Finding that means reading
the whole file, which the program that starts the helper does with
`astar_transcript::models::check`.

## What it can reach

It opens the model files a question names, for reading. It writes no files of
its own and opens no network connection. (On a Mac, the system keeps its usual
cache of compiled GPU programs for it.) Downloading models is the business of the program
that starts it (`astar_transcript::models`).

It runs at a lower priority than other programs. It ends when its stdin does.
If the program that started it dies during an over, the helper finishes that
over first, because it notices only when it next reads or writes.

## Licence

The helper is AGPL-3.0-only, like the rest of astar. Section 17 of
[`LICENSE-EXCEPTIONS.md`](../../LICENSE-EXCEPTIONS.md) has the licences of
Whisper and the model files.
