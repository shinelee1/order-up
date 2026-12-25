<div align="center">
  <img src="Assets/printer.png" alt="Order Up's ivory receipt printer" width="250">
  <h1>Order Up!</h1>
  <p><strong>A little restaurant for your real life.</strong></p>
  <p>A native tactile productivity desk for macOS.</p>
</div>

Order Up turns everyday tasks into the tickets of a restaurant shift. Write them on a guest check, hang them on the order rail, print them, and spike them when they're finished. Wind a tomato kitchen timer when it's time to focus.

<img src="Assets/spike.png" alt="Steel receipt spike artwork" width="128"> <img src="Assets/tomato-rotary.png" alt="Red mechanical tomato timer artwork" width="208">

## What you can do

- **Write a check:** name tickets directly on the server pad, add orders, tags, notes, and due dates.
- **Hang it up:** peel the corner and drag the paper to the order rail; bring it back to work on it.
- **Order up:** print a receipt, check off tasks, and file it on the spike.
- **Focus:** turn the tomato's numbers to set a timer and associate it with a named ticket.
- **Plan your day:** selectively import events from Apple Calendar, including synced Google calendars.
- **Make it yours:** rearrange the transparent desktop objects and pick fonts installed in Font Book.

## Get started

You do need macOS 14 Sonoma or later. This is an early preview.

**From Releases:** download the macOS disk image if available, open it, and drag Order Up into Applications. Preview builds are ad-hoc-signed, not notarized by Apple; Gatekeeper may block them. If that happens, use the source-build instructions below. Do not disable Gatekeeper.

**Build from source:** download the source ZIP from Releases (or Code → Download ZIP), extract the folder, and install Apple's free Command Line Tools if needed:

```sh
xcode-select --install
```

In Terminal, type `cd ` followed by the path to the extracted folder (you can drag the folder onto Terminal). Then:

```sh
bash build.command
```

The script builds and launches **Order Up.app**. No paid developer account, Google API credentials, or app login is required for a local build.

See the [user guide](docs/USER-GUIDE.md) for detailed controls, calendar setup, and known limitations.

## Calendar & privacy

Order Up obtains calendar events from macOS EventKit after permission is granted. It only reads the selected calendars and does not write changes back to Google Calendar. To connect a Google account, first add it in Apple Calendar, then choose Calendar on the Order Up pad and select the calendars you want.

Your tasks, focus sessions, preferences, and receipts are stored locally on your own Mac. They are not part of this repository or a shared server. Native Google Tasks lists are not supported.

## Development

```sh
bash build.command --no-launch           # compile the native app
bash build.command --no-launch --universal # compile for arm64 + x86_64
bash package.command                     # generate a preview DMG in dist/
```

The GitHub Actions build runs on macOS and produces an ad-hoc-signed preview artifact. It checks compilation and packaging, not the interactive paper physics. Before distributing a build, test the app on a real Mac.
See the [publishing guide](docs/PUBLISHING.md) if you own this project and want to publish your own repository.

## Status

This is a personal project in active development, not a polished or notarized App Store release. Paper and timer interactions are evolving; bug reports are welcome. The pictures above are the actual in-app artwork, not screenshots of a running app. A short screen recording can also be added after reviewing it for private data.

See [licensing](LICENSE-NOTICE.md) for usage terms.
