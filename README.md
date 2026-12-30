# ZStory Voice

Original iOS Z-machine interactive fiction interpreter for VoiceOver.
Type a command, press Enter, and the result is read aloud
(VoiceOver announcement by default, app voice or off selectable).

Version 0.1.0 build 1.

## Features
- Z-machine versions 1-8 core (v3/v5/v8 stories are the tested path;
  v6 graphics/window opcodes are stubbed, text still plays).
- Ship-empty: no bundled stories except a tiny original Sample Room
  written for this app. Import .z3/.z4/.z5/.z6/.z7/.z8 and .zblorb/.blorb.
- Archive unpacker: .zip (stored/deflate, nested), .tar, .gz, .tar.gz/.tgz,
  with spoken progress, checksum checks, path-traversal and size guards.
  .rar/.7z/.sit are reported loudly as unsupported, never silently.
- IF Archive browser: categories (Z-code plus language subdirectories),
  search by title/description, spoken download progress, then automatic
  unpack and import. Source: https://ifarchive.org/indexes/if-archive/games/zcode/
- Blorb sounds: AIFF, MOD tracker music (rendered to WAV in-app),
  external sound files in the story folder, Infocom bleeps.
  Ogg Vorbis sounds are announced as unplayable on iOS rather than silent.
  Pictures are counted and reported; the story text is the description.
- Save/restore (game-requested and manual snapshots), undo via story,
  command history, quick verbs, status line readout, documents (feelies)
  from the same package read aloud.

## Build
GitHub Actions workflow `build.yml` (upload whole to
`.github/workflows/build.yml`): host tests, XcodeGen, unsigned IPA
artefact `ZStoryVoice-ipa`. Install with iLoader (preserves entitlements)
or your usual sideload route; it is a normal app, LiveContainer also fine.

## Tests
`swiftc -O Shared/*.swift Tests/*.swift -o /tmp/tests && /tmp/tests`
covers the sample story end to end, zip/nested zip/tar.gz unpacking,
Blorb parsing with sounds, MOD rendering, and IF Archive index parsing.
