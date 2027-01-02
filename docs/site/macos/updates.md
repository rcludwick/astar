---
icon: lucide/circle-arrow-up
---

# New versions of astar

At the bottom left of the astar window, next to the gear, is the version you are
running, such as `0.1.37-beta`. When a newer one has been published, a small
**Update** button appears beside it. In a narrow window the button moves to a
line of its own, under the version.

Rest the pointer on the button to see which version is out: "astar 0.1.38-beta
is available", for example. VoiceOver reads the same words.

This notice is in the macOS app. The Windows/Linux client is paused and does not
have it.

## Installing the new version

Click **Update**. Your browser opens that version's page on GitHub, which has
the download and the notes on what changed. That is all the button does: astar
does not download or install anything by itself, and it keeps running as it was.

To install the new version:

1. Download the `.dmg` file from that page: `astar.dmg` for a Mac with Apple
   silicon, or `astar-intel.dmg` for a Mac with an Intel processor. The Intel
   file is added after the other one, so if it isn't there yet, come back later.
2. Quit astar.
3. Open the file, and drag `astar.app` to Applications. When the Finder asks,
   choose to replace the old one.

You can also leave the button alone. It stays where it is, and nothing else in
astar changes or interrupts you.

## When astar looks

astar's website carries a small public file that lists every published version.
astar downloads that list, finds the version you are running in it, and checks
whether a newer one is there. The comparing happens on your Mac.

There are two moments when astar may look:

* when it starts
* when its window appears: you open it, bring it back from the Dock, or unhide
  astar

Most of those moments pass without a request. After a look that worked, astar
does not look again for 24 hours. After one that failed, because you were
offline for example, it waits one hour. Nothing runs on a timer in between, so
if you leave the window open for a week, astar does not look during that week.

astar keeps the last list it downloaded. That is why the button can be there
again as soon as you start astar, even with no network.

## Turning it off

Open Settings → **Updates** and turn off **Tell me when a new version is out**.
It is on by default. The words under the switch are: "astar asks its website
about once a day. It sends nothing about you or your station."

With the switch off, astar does not ask at all, and the button goes away if it
was showing. When you turn the switch on again, the button comes back at once if
the list astar kept already names a newer version. astar downloads a fresh list
at the next of the moments above, if enough time has passed since the last look.

The switch belongs to this Mac. It is not part of an exported `.astarconfig`
file, so importing somebody's settings never changes it.

## What is sent

The request is a plain download of
[the list](https://rcludwick.github.io/astar/api/v1/releases.json), the same
file for everybody. It does not contain your callsign, your node number, or the
version you are running. These are the parts of the request worth knowing about:

* **The program's name.** astar gives it as `astar`, with no version number.
* **A language line.** The request has a line called `Accept-Language`, which
  web browsers also send. astar always sets it to `en`, so it says nothing about
  the languages you use.
* **A tag for the list astar already has.** The server hands out this short code
  with the file. astar sends it back the next time, so the server can answer
  "nothing has changed" instead of sending the list again. It identifies the
  file, not you.

astar keeps no cookies from the website. The website is hosted by GitHub, so
GitHub's server sees the network address the request comes from, as it does for
any web page you open there.

## When there is no button

Usually it means that you have the newest version. It can also mean that astar
doesn't know about a newer one, and the two look the same on purpose: a failed
look shows no error. There are three ways that can happen:

* **astar has not looked since the new version came out.** It looks about once a
  day, and only at the moments listed under [When astar looks](#when-astar-looks).
* **The website could not be reached**, or its answer made no sense. astar keeps
  the list it had and tries again later.
* **Your version is not in the list.** This happens with a copy you built
  yourself from source that already carries the next version's number. astar
  can't know whether that copy is older or newer than the published ones, so it
  shows nothing.

To check for yourself, compare the version at the bottom of the window with the
newest one on the
[releases page](https://github.com/rcludwick/astar/releases).
