# Changelog

## 0.9.4 – 2026-12-28

- A needle that is set down and lifted again quickly no longer leaves the song running in Spotify: the app checks that Spotify is really quiet, and pauses it again if the song began late

## 0.9.3 – 2026-12-28

- The settings show the version at the top; a click opens the page with what is new. Below it is the link to the source on GitHub

## 0.9.2 – 2026-12-28

The sound no longer breaks off while the Mac is busy with other things.

- The sound thread runs with a fixed share of time and has 64 ms in hand; opening devices has a thread of its own
- The units catch up after a pause, so that Spotify is not set to another place because of it
- Radio keeps up to twenty seconds in hand, and a larger cushion after a station ran dry
- Settings are written, and sound that is no longer used is freed, outside the window's thread
- The system does not slow the app down while it plays covered by other windows
- `KAYATO_WATCH=1` prints every ten seconds how evenly sound and pictures came

## 0.9.1 – 2026-12-27

Less work for the Mac.

- The turntable is drawn in the pixels of the screen instead of four times as many; edges and grooves stay smooth
- New in the settings: at most 60 pictures a second for the turntable
- The turntable is not drawn while nobody can see the window
- The spectrum of the GR-777 takes far less computing, and none in silence

## 0.9.0 – 2026-12-27

First public version: the whole stack as a native app in Blood.

- PL-333, GR-777, F-550RDS, PD-7700, CT-737, PDL-50, N-737, Z-5500 and A-676
- Spotify in every player, internet radio, own files, YouTube in the official player, recording as MP3
- Mac sound through the amplifier, AUX input, infrared through Home Assistant
- Profiles with units, power, size and place on the screen
- Record, disc and cassette lie in their units again after a restart
- English and German
