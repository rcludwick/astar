---
icon: lucide/audio-waveform
---

# The call spectrum

During a call, astar can draw the sound as it goes by: which pitches are in it,
and how loud each one is. That picture is called a **spectrum**. A low hum shows
up on the left, a whistle on the right, and a voice as a group of humps in
between.

It is useful for questions the meters can't answer. The meters tell you *how
loud* a station is. The spectrum shows you *what* is loud: a voice, mains hum, or
a steady tone from something electrical nearby.

There are two views. **2D** shows the sound right now. **3D** shows the last three
seconds, or six if you like. This page covers opening the graph, reading each
view, and the settings that change how it moves and looks.

The call spectrum is in the macOS app. The Windows/Linux client is paused and
does not have it.

## Opening Levels & Spectrum

1. Connect to a node or reflector. The graph is only there during a call.
2. Click **Levels & Spectrum** in the call card, under the meters.

Two graphs open. The upper one is the *level* graph: loudness over time, with the
newest sound at the right. The lower one is the spectrum.

Click **Levels & Spectrum** again to fold them away. astar remembers whether you
left it open. While it is folded, or when no call is up, astar doesn't draw the
spectrum or keep any of it.

In both views, **red** is what you transmit (TX) and **green** is what you receive
(RX), the same colors as the meters. You can
[give the 3D view rainbow colors](#choosing-the-3d-colors) instead.

## Reading the 2D view

2D is the view you see first. It draws the sound at this moment as a line.

* **Left to right is pitch**, which is measured in hertz (Hz), or vibrations a
  second. The marks along the bottom run from 100 Hz to 7.9 kHz (7,900 Hz). The
  last mark is always the top of what the graph can show. The spacing is
  stretched toward the low end, where most of a voice is, so 100 to 500 Hz takes
  up more than a third of the width.
* **Height is loudness**, in decibels below the loudest level digital audio can
  hold (dBFS). The top of the graph is 0 dBFS, that loudest level. The bottom is
  −120 dBFS, which is silence. The faint line across the middle is −60 dBFS.

Many calls carry telephone-quality sound, which stops at about 4 kHz. The graph
can still show something to the right of the **4k** mark on those calls. In red,
that is sound from your microphone that the call doesn't carry. In green, it is
a fainter mirror image of the voice, made when astar converts the sound to its
own sample rate.

When both directions have sound at once, as with a node that repeats your voice
back while you talk, 2D draws both lines, one over the other.

## Reading the 3D view

Click **3D** in the graph's top right corner. astar remembers the choice; click
**2D** to go back.

<figure markdown="span">
  ![The 3D call spectrum: green and red peaks rising from a dark floor, tallest where a voice is loudest, smaller toward the back](../images/macos-spectrum-3d.png){ width="422" }
  <figcaption>The 3D view of a sentence spoken by a computer's voice: receiving, then transmitting (red), then receiving again.</figcaption>
</figure>

This is the angle you see first, and the one described here. You can also
[look from another angle](#looking-from-another-angle).

Picture the 2D line standing at the front of a dark stage. It never leaves, and it
follows the sound right now. Behind it stand the lines from just before, each a
**ridge** that slides toward the back as it gets older. A ridge takes three seconds
to get there, so the back row shows what you heard three seconds ago. Ridges get
smaller and fainter as they move away.

astar measures the sound about 62 times a second, and every measurement gets a ridge
of its own. Three seconds of sound are nearly 190 of them, standing so close
together that they look like a landscape: a held note is a long wall, a word is a
hill, and the gap between two words is a valley.

The stage itself, the dark **floor**, stays still. A line shows only where there is
sound to lift it off the floor, and it fades away where it comes back down.

The front line is drawn thicker than the rest. In Outlines, the style astar starts
with, it is brighter too, so you can always find the sound of this moment. Each ridge behind it has exactly the shape the front line
had when that sound was heard, and keeps it all the way to the back. Nothing is
skipped: even a click leaves a ridge. If the sound stops arriving altogether, the
front line sinks to the floor and the ridges go on moving back. You can change [how
often the graph moves](#changing-how-often-the-graph-moves) and [how far back it
goes](#choosing-how-far-back-3d-goes).

Pitch still runs from left to right. The marks along the bottom line up with the
front ridge; the ridges behind are narrower, so a tone that holds one pitch draws a
trail leaning toward the middle.

**Height and color both show loudness.** The louder a pitch, the taller the ridge
there, and the further its color has moved along this list:

| | Quiet to loud |
|---|---|
| **Received** | dark teal, green, yellow, pale yellow |
| **Sent** | purple, red, orange, pale yellow |

The loudest parts of the two look much alike. The lower part of a ridge tells you
which one it is. These are the colors astar starts with; there is also a
[rainbow](#choosing-the-3d-colors).

The 3D graph is dark even when your Mac is in light mode, because these colors show
up best that way. The 2D graph and the rest of the window follow the mode you chose.

The 3D view covers a smaller range of loudness than 2D, so that a voice stands
out from the noise around it. Anything quieter than −50 dBFS is not drawn, and a
ridge reaches its full height at −20 dBFS. You can
[move the lower limit](#setting-the-3d-noise-floor).

**Silence draws nothing.** You see only the floor, and nothing on it moves. A pause
between two transmissions is a bare strip of floor between their ridges, and the
longer the pause, the wider the strip.

If you were in 2D and switch to 3D in the middle of a call, the last few seconds
are already there, because astar keeps them whenever the graph is open. They are
cleared when the call ends, when you fold the graph, or when you open another page
such as Settings.

### 3D shows one signal at a time

A ridge is either sent sound or received sound, never both. While you are
transmitting, 3D shows what you send, in red. The rest of the time it shows what
you receive, in green. (In rainbow colors the two look the same.)

This matters on a node that sends your own voice back as you talk. In 3D the
returning sound doesn't appear until you stop transmitting. Use 2D to see both at
once.

### Near ridges can hide far ones

The ridges are solid, like hills. A loud one at the front covers quieter ones
behind it. The hidden sound was still heard and measured; it is only out of
sight. Turn the graph to look past the side of the tall ridge, or drag it all the way
down to look from straight above, where nothing is hidden. The next section shows
how. You can also wait for the ridge to move back, or switch to 2D to look at the
current sound by itself.

## Looking from another angle

Put the pointer on the 3D graph, hold the mouse button down and drag. The stage
moves as if you had taken hold of its front edge:

* **Drag left or right** to turn the stage that way. It turns up to 45 degrees to
  either side.
* **Drag down** to look from higher up, until you are straight above it. **Drag up**
  to come down again, until you are level with the floor.

The graph stops at those limits, and moves again as soon as you drag the other way.

<figure markdown="span">
  ![The 3D call spectrum from high above and turned to the right: separate hills of sound stand on a dark floor, drawn in colored lines. Green ones, received, are at the front and at the back, and red ones, sent, in between](../images/macos-spectrum-3d-turned.png){ width="422" }
  <figcaption>Made-up sound with a few short syllables, from 60 degrees above the floor and turned 25 degrees to the right. The arrow beside RX goes back to the usual angle.</figcaption>
</figure>

Up to 80 degrees the ridges stay as tall as at the usual angle, so a loud one still hides
what is behind it. How much color the surface between the lines has depends on the
[3D style](#choosing-the-3d-style): with Outlines, the one astar starts with, only the
lines have color, and the surface is as dark as the floor. In the last 10 degrees every
style turns into the same picture. The surface takes on the full color of the sound, the
lines at the back stop getting fainter, and the ridges flatten, until the graph is a flat,
colored map with nothing hidden.

From level with the floor the ridges stand right behind one another, and only what
rises above the ones in front is visible.

Some of the marks for pitch disappear when the stage is turned far to one side. The
front edge is shorter then, and there is no room for all of them.

### Straight above

<figure markdown="span">
  ![The 3D call spectrum from straight above: a flat, dark rectangle with rows of colored patches. The rows at the bottom and at the top are green, and one between them is red](../images/macos-spectrum-3d-above.png){ width="422" }
  <figcaption>The same sound from straight above. The newest is at the bottom.</figcaption>
</figure>

Keep dragging down and the hills end up flat, like a map. Radio operators call this
kind of picture a **waterfall**. Left to right is still pitch. The bottom edge is the
sound right now, and the top edge is the oldest.

That is how it looks when the stage isn't turned. If you turned it to one side first, it
stays turned as you rise, and the whole map lies at a slant. Drag left or right until it
is straight. A double-click straightens it too, but it also takes you back down to the
usual 20 degrees.

You can't see height from here, so **color alone shows loudness**. The
[colors](#choosing-the-3d-colors) mean the same as before. In green and red, a pale
yellow patch is a loud one. In rainbow colors, a loud patch is red. Nothing hides
anything else: a held note is a stripe from the front edge to the back, and a word is a
patch with dark floor around it.

### Going back to the usual angle

As soon as you turn the graph, a small round arrow appears near its top left corner.
Click the arrow, or double-click the graph, to go back to the usual angle. That is 20
degrees above the floor, and not turned.

astar remembers the angle when you let go of the mouse button, and still has it the
next time you start the app. The call spectrum and the
[mic analyzer](mic-analyzer.md) share it, so turning one turns the other.

Dragging changes only the picture. You can hold Space to talk while you drag.

Only your Mac's graphics chip can draw the graph turned. If the chip reports an error
while it does, or can't do it at all, the graph goes back to the usual angle. It then
can't be turned, and has no arrow, until you next start astar. The mic analyzer stops
turning as well. astar keeps the angle you chose and tries it again at that next start.
The same goes for a graph that
[the processor draws](#changing-how-often-the-graph-moves).

## Changing how fast peaks fall

Speech changes too fast to follow if every peak vanishes the instant the sound
stops. So astar lets each peak fall at a steady rate instead, called the
**decay**.

Open Settings (⌘,) → **Spectrum** and drag **Decay**. It is measured in decibels
per second (dB/s):

| Decay | What you see |
|---|---|
| **800 dB/s** (the default) | A peak drops from the top of the graph to the bottom in about 0.15 seconds. |
| Lower, down to 50 dB/s | Peaks linger, which makes a short sound easier to catch. At 50 dB/s a full-height peak takes 2.4 seconds to fall. |
| Higher, up to 1600 dB/s | The graph follows the sound more closely and looks busier. |

The change takes effect as you drag. It applies to both views and to the
[mic analyzer](mic-analyzer.md), and it changes only the picture, never the audio. In 3D, a
low setting gives each sound a long slope toward the front, because the peak is
still falling as the next ridges are made.

## Changing how often the graph moves

Each time astar redraws the graph is called an **update**. More updates in a second
make the motion smoother, and keep the processor busier.

Open Settings (⌘,) → **Spectrum** and choose under **Updates**:

* **30 a second** (the default).
* **60 a second** is smoother and uses more power. If your Mac is on battery, or
  busy with other work, 30 is the better choice.

This applies to both views. It changes only how often you see the graph move. The 3D
view has the same ridges either way, because an update brings in every one made since
the last. Peaks fall at the same speed, too.

The ridges of the 3D view are drawn by your Mac's graphics chip, the GPU, which
leaves the processor less to do. There is nothing to set. When you first open the
3D view, astar checks that the GPU can draw it. If it can't, or if it reports an
error later at the usual angle, the processor draws the ridges instead until you next
start astar. The same happens if the GPU ever keeps astar waiting for half a second,
from whatever angle you are looking. Drawing is more work for the processor, so it draws
only about 30 of the ridges, spread evenly from front to back, and only from the usual
angle. You see the same sound, with wider gaps between the lines. If the GPU reports an
error while the graph is turned, you lose less: it goes on drawing every ridge, but
[only from the usual angle](#going-back-to-the-usual-angle).

## Choosing how far back 3D goes

**3D history**, under Updates, sets how much of the past the 3D view holds:
**3 seconds** (the default) or **6 seconds**. That is how long ago the sound in the
back row was heard. The graph itself doesn't say which one you chose; the tip on the
2D / 3D switch does.

With 6 seconds the ridges slide back half as fast, so you have longer to look at a
sound before it leaves. There are twice as many of them on the same floor, about 375,
and each word takes up half as much of it.

## Setting the 3D noise floor

Every signal has some noise under it: hiss, a fan, the hum of a room. The **noise
floor** is the level where the 3D view starts to draw. Sound quieter than that is
left out, and only louder sound rises from the dark floor.

Open Settings (⌘,) → **Spectrum** and drag **3D noise floor**. It goes from −80 to
−30 dB in steps of 5, measured like the heights above, in decibels below the
loudest level digital audio can hold.

| 3D noise floor | What you see |
|---|---|
| **−50 dB** (the default) | A voice stands up, and most of the noise around it is left out. |
| Lower, down to −80 dB | Quiet sounds rise too. Every ridge gets taller, so the near ones hide more of the far ones. |
| Higher, up to −30 dB | Only the loudest parts of a voice stand up. Fewer ridges are hidden, but a quiet station may look like silence. |

A ridge still reaches its full height at −20 dBFS, wherever you put the floor. The
setting doesn't touch the 2D view or the audio.

You will see the new floor when you go back to the call. Opening Settings clears
the graph, so the ridges start again from the front and take three seconds to fill
it, or six with the longer history.

## Choosing the 3D colors

Under the noise floor, **3D colors** has two choices:

* **Green / red** (the default) shows who is talking: received sound is in greens,
  and sent sound is in reds.
* **Rainbow** shows loudness only. Quiet sound is indigo, and as it gets louder it
  turns blue, cyan, green, yellow, orange and then red. It has more colors, so
  small differences in loudness are easier to see, but sent and received sound
  look alike.

With Rainbow on, the TX and RX labels in the corner of the 3D view would name
colors that aren't there. A small strip from **quiet** to **loud** takes their
place. The 2D view stays red and green.

## Choosing the 3D style

Each ridge is a shape: a line along the top, and an inside between that line and the
floor. **3D style**, right under 3D colors, sets how the two are painted. There are
four choices, and each has a small picture of the graph above its name, so you can see
what you are picking. The pictures are drawn in whichever 3D colors you chose. Click
one, and a ring around it shows that it is chosen.

<figure markdown="span">
  ![The 3D style setting: four small pictures of the 3D graph, named Outlines, Solid, Tinted and Dark lines. Outlines, the chosen one, has a blue ring. The same hills are drawn as colored lines, filled with color, filled more faintly, and filled with color under dark lines](../images/macos-spectrum-3d-styles.png){ width="312" }
  <figcaption>The 3D style setting, with Green / red colors.</figcaption>
</figure>

In this table, the **sound's own color** means the color the front line has in
Outlines at that loudness.

| 3D style | What a ridge looks like | When it helps |
|---|---|---|
| **Outlines** (the default) | A colored line. The inside is as dark as the floor. | You want to follow each measurement by itself. |
| **Solid** | The inside is filled with the sound's own color. The line is nearly the same color, so it barely stands out. | You care about the shape of the hills more than the single lines. |
| **Tinted** | The inside has the same color at a lighter strength (45%) over the dark floor, and the line keeps its full color. | You want the hills to look solid and still pick out the lines. |
| **Dark lines** | The inside is filled, and the line is drawn at a quarter of its brightness. | You want filled hills with dark stripes that show where one measurement ends and the next begins. |

The color inside a ridge doesn't fade toward the back the way its line does. Close to
the noise floor it fades into the dark floor, just as a line does.

In the [mic analyzer](mic-analyzer.md) the lines of a steady tone stand very close
together, so with **Dark lines** such a tone looks mostly dark.

Seen from [straight above](#straight-above), all four are the same picture.

The mic analyzer has a 3D view as well. It follows all the 3D settings above except the
noise floor.

All of these settings are remembered, and so is the angle you turned the 3D view to.
They are part of **Window and panel state** when you
[export your settings](configs.md#export).

## Reduce Motion and VoiceOver

In 3D the ridges glide back. If you turn on **Reduce Motion** in macOS System
Settings → Accessibility, they stand still and move back in steps instead: ten steps a
second, or five with the 6-second history. The new ridges of that time come in
together at each step. The line at the front still follows the sound.

Reduce Motion doesn't change dragging: the graph still turns with the pointer.

VoiceOver reads the 2D / 3D switch as "Spectrum view", with the current choice.
It skips the drawing itself. When the graph is turned, VoiceOver also finds the arrow
that takes it back, and reads it as "Reset the 3D angle". Turning the graph needs a
mouse or trackpad for now. In Settings it reads the noise floor as, for example,
"-50 decibels".
