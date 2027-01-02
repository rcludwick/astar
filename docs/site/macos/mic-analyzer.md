---
icon: lucide/mic
---

# The mic analyzer

Sit quietly in front of a live microphone and it still hears something: a computer
fan, the hum of a power supply, a thin whine from a USB adapter. The people you talk
to hear it too, under your voice. The mic analyzer shows you that sound and can
take the steady tones out of it.

It saves what it finds as a **mic profile**: a named list of the tones to remove from
one microphone. The narrow filter that removes one tone is called a **notch**. This page covers
making a profile, and reading the graph that helps you do it, in 2D and in 3D.

The analyzer listens to the microphone on your own computer. It never transmits. If
you open it while a call is using the microphone, it says so, and it starts by itself
when the call ends. It is in the macOS app. The Windows/Linux client is paused and does not have it.

## Making a mic profile

1. Click **+** next to **Mic Profile** in Quick settings. The Mic Analyzer opens, and
   the graph starts to move.
2. Choose the microphone by its name in the **Microphone** list, and type a name
   under **Profile name**. A profile belongs to one particular microphone, so it
   cannot be saved while the list says **System Default**. A red outline with a red
   triangle beside it means that more than one microphone has that name. astar can't
   tell them apart, so it can't open the one you choose. Unplug one of them. If one is
   a combined (aggregate) device you made yourself, you can rename it in *Audio MIDI
   Setup* instead.
3. Click **Analyze** and stay silent until the graph shows its result, about two
   seconds. astar looks for steady tones louder than the **threshold**, which the
   next section explains.
4. Look at the red marks. Each one is a tone the profile will remove, with its
   frequency in hertz (Hz, vibrations a second).
5. Click **Save mic profile** (just **Save** in a narrow window). The profile is now
   in use.

If nothing is louder than the threshold, there is nothing to remove. You can save
that too: the profile then changes nothing.

**Harmonic comb** is experimental. It looks for tones that belong together, such as
a hum and its multiples.

## Reading the graph

The graph shows which pitches the microphone hears, and how loud each one is.

* **Left to right is pitch**, from 100 Hz to 3.9 kHz (3,900 Hz). The low end is
  stretched, because most of a voice is there.
* **Height is loudness**, in decibels below the loudest level digital audio can hold
  (dBFS). A larger minus number is a quieter sound.

Three kinds of mark are drawn on it:

| Mark | What it is |
|---|---|
| **Orange dashed line** | The *threshold*. Analyze removes steady tones that rise above it. Drag the **Threshold** slider under the graph, from −100 to −20 dBFS, and the line moves with it. |
| **Gray dotted line** | The *background*: how loud the noise around the tones is, averaged over the last second. It is only a guide for placing the threshold. |
| **Red dashed lines** | The tones Analyze found. When several are close together, some go without a number. In 3D they are see-through red sheets instead of lines. |

Put the threshold above the background and below the tops of the tones you want
gone. Moving it after Analyze clears the result, so click **Analyze** again.

## Seeing the last few seconds in 3D

Above the graph, at the right, is a **2D / 3D** switch. **2D**, the view you see
first, is the sound right now. **3D** also shows what came before it. astar remembers
your choice, separately from the one for the [call spectrum](spectrum.md).

<figure markdown="span">
  ![The mic analyzer in 3D: three tones stand as straight walls running from the front to the back, over low, uneven noise. A word spoken in the middle is a single hump. Orange and gray lines cross the front, and a see-through red sheet stands along each tone](../images/macos-mic-analyzer-3d.png){ width="448" }
  <figcaption>A made-up microphone with three steady tones. Someone said a short word a second and a half ago.</figcaption>
</figure>

The line at the front is the sound right now. The lines behind it are the sound from
just before, sliding toward the back as they get older. The analyzer measures the
microphone about 31 times a second, and each measurement gets a line of its own. The
back row is the sound of three seconds ago, or six if you choose the longer history
in Settings.

This makes a steady tone easy to tell from everything else. A tone that never stops
is in every line, so it builds a wall from the front to the back. A word or a knock
is in only some of them: it makes a hill, which moves away. The walls are what a mic
profile can remove.

The marks mean the same as in 2D:

* The **threshold** and **background** lines cross the front of the graph. Compare
  them with the front line only: older sound is drawn smaller and higher up, so it
  can seem to cross them.
* Each tone Analyze found has a **see-through red sheet** standing along it, from the
  front to the back, with its frequency at the front. You look at a sheet near the
  middle of the graph edge on, so it looks like a single red line. Tones very
  close together share one sheet.

You can drag this graph to
[look from another angle](spectrum.md#looking-from-another-angle), like the call
spectrum. The two share one angle, so turning one turns the other. The marks turn with
the graph:

* The **red sheets** stay on their tones. From straight above you look down on their
  top edges, and each is a thin red line from the front to the back. When the graph
  is turned far to one side there is less room at the front, so some sheets lose their
  number. If the tones are close together, all of them can. Double-click the graph to
  see the numbers again.
* The **threshold** and **background** lines show a height, and height can't be seen
  from straight above. So they fade out as you near the top. Drag upward to come down
  again, or double-click the graph, before you move the threshold.

From above, a steady tone is an unbroken stripe from the front to the back, and a word
is a patch that moves away.

The bottom of the 3D graph is −100 dBFS and the ridges reach their full height at
−20 dBFS, the same range as the threshold slider. A microphone's noise is much
quieter than a call, so the **3D noise floor** setting, which belongs to the call
spectrum, does not change this graph.

The 3D graph is dark even when your Mac is in light mode, and so is the switch above
it. The colors show up best that way.

Changing the microphone starts the graph afresh, and so does leaving the page.

## Settings that change the graph

Five settings in Settings (⌘,) → **Spectrum** apply here as well as to the call
spectrum:

* **Decay** is [how fast peaks fall](spectrum.md#changing-how-fast-peaks-fall).
* **Updates** is [how often the graph moves](spectrum.md#changing-how-often-the-graph-moves),
  30 or 60 times a second. At 60 the lines glide more smoothly, but there are no more
  of them, and the front line does not change more often.
* **3D history** is [how far back 3D goes](spectrum.md#choosing-how-far-back-3d-goes),
  3 or 6 seconds.
* **3D colors** is [Green / red or Rainbow](spectrum.md#choosing-the-3d-colors). There
  is only one signal here, so Green / red draws it in the greens of received sound,
  with no TX and RX labels. Rainbow has its strip from quiet to loud.
* **3D style** is [Outlines, Solid, Tinted or Dark lines](spectrum.md#choosing-the-3d-style).
  A steady tone's lines stand very close together here, so with Dark lines it looks
  mostly dark.

VoiceOver reads the switch as "Spectrum view", with the current choice, and reads
the threshold from its slider. It skips the drawing itself. When the 3D graph is turned,
VoiceOver also finds the button that takes it back, "Reset the 3D angle".
