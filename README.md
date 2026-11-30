# Morse BBS (Godot rebuild)

Godot 4 rebuild of `../morse_game` (the Python/pygame version). Same game,
same BBS/telegraph aesthetic, same word-decoding gameplay — new engine.

## Running it

1. Clone the repository: `git clone https://github.com/woohung/morse_game_godot.git`.
2. Install **Godot 4.7.2 Standard**. In the Project Manager, import
   `morse_game_godot/project.godot`, open it, and press **F5**.
3. Select **RADIO SCHOOL** with the arrow keys and Enter. Tap **Space** for
   a dot or hold it past about 0.3 seconds for a dash.

No Python, no venv needed for this part — it's pure GDScript.

## Desktop exports

Install the matching Godot export templates, then use **Project → Export**.
The included presets target Windows x64, macOS universal, and Linux x64.
Export to a separate folder rather than the source directory. The macOS
preset uses ad-hoc signing for local builds; it does not notarize the app.

The presets bundle the game's original sounds. The Linux build is playable
with SPACE; to use the Pi's physical key, follow the source-run instructions
below or place `hardware/key_bridge.py` beside the exported executable.

## What's here

Ported 1:1 from the Python source (`../morse_game/src/`):

| Godot (`autoload/`)     | Python original                         |
|--------------------------|------------------------------------------|
| `Config.gd`               | `core/config.py` (timings, palette, difficulty) |
| `MorseDecoder.gd`         | `core/morse_decoder.py`                 |
| `WordGenerator.gd`        | `core/word_generator.py`                |
| `HighScores.gd`           | `data/high_scores.py` (now under `user://`) |
| `GameState.gd`            | `core/game_state.py`                    |
| `GameController.gd`       | `core/game_controller.py`               |

`scripts/Main.gd` replaces `ui/renderer.py` + `input/event_handler.py`: it
draws the whole BBS terminal as a fixed character grid (`draw_char` per
cell, so layout is exact regardless of which font is loaded) and dispatches
keyboard input, covering every screen (see "A shift at the telegraph" below).

`shaders/overlay.gdshader` + `scripts/Overlay.gd` give the CRT scanline/
vignette look plus a transient RGB-split glitch on wrong input, as a
post-process shader instead of per-pixel surface manipulation — cheaper and
looks better than the pygame version's approach.

## Telegraph key (Raspberry Pi)

Wire a straight key exactly like the original game: one lead to **GPIO17**
(BCM, physical pin 11), the other to **GND** (e.g. physical pin 9). No
resistor needed — the internal pull-up is used.

Godot can't read GPIO, so `hardware/key_bridge.py` (system `python3` +
`gpiozero`, both preinstalled on Raspberry Pi OS — no venv) watches the pin
and sends `DOWN` / `UP <seconds>` datagrams to `127.0.0.1:5005`.
`autoload/TelegraphKey.gd` listens there and **starts the bridge itself** on
Linux, and the bridge exits when the game does. The key acts exactly like
SPACE: starts the round on the "connecting" screen, dot/dash in game and
practice. Menus and callsign entry also work with the key (see below).
The status bar shows `KEY ONLINE` when the bridge is alive.

- On the first run from a fresh clone, open `project.godot` in the Godot
  editor to import the assets, or run `godot --headless --path . --import`.
  Then run `./run_pi.sh` (fullscreen). If Godot is outside your PATH, set
  `GODOT=/path/to/godot ./run_pi.sh`.
- Kiosk (the stand): `./kiosk_pi.sh --install` once. With the Pi's desktop
  autologin, the game then starts fullscreen on boot, hides the mouse
  pointer, and is started again if it crashes — no mouse needed. ESC
  doesn't leave the main menu and there's no exit item: only
  **Ctrl+Alt+Q** closes the game, for good (the desktop icon or a reboot
  starts the kiosk again). To restart it, just kill Godot;
  `./kiosk_pi.sh --uninstall` takes it out of the autostart.
- Check wiring without the game: `python3 hardware/key_bridge.py --test --no-meter`
  and tap the key — prints `DOWN` / `UP 0.1234`.
- Different pin: `python3 hardware/key_bridge.py --pin 27`, and change the
  arguments in `TelegraphKey._start_bridge()`.
- Disable the bridge: run Godot with `-- --no-key-bridge`.
- Every key press is logged by the bridge (`key_bridge: DOWN` / `UP 0.1234`)
  to Godot's stdout — `run_pi.sh` output, e.g. `/tmp/morse_godot.log`.

## Key commands (Morse on the menus)

The telegraph key (or SPACE) keys whole commands on the menu-like screens;
each screen prints its codes. Letter timing is the same adaptive `Rhythm` as
in play. Decoding commits after the inter-letter pause, so a command is
keyed without a pause inside it, with a pause between its letters.

| Screen | Code | Action |
|---|---|---|
| Main menu | `...` | START SHIFT |
| | `.-.` | RADIO SCHOOL |
| | `.-..` | STATION LOG |
| | `........` (`HH`) | clear the pending menu input |
| Class select | `-.` / `-..-` / `-` | NOVICE / EXTRA / TELEGRAPHER (starts) |
| | `...-.-` or `-...` | back to menu |
| Callsign | `A-Z` `0-9` `-` | type the callsign |
| | `.-.-.` | CONFIRM |
| | `........` | DELETE last character |
| | `...-.-` | MENU (abort) |
| Station log | `-` | next table |
| | `...-.-` or `-...` | MENU |
| Key check | Dot, dash, then another short press | calibrate and start on release |
| | Hold 2 seconds and release | MENU |
| During a shift | `........` (`HH`) | clear current letter input (like C) |
| | `...-.-` (`SK`) twice within 10 seconds | abort without logging the shift score |
| Radio school | `...-.-` | MENU |
| | `-...-` | NEXT MODE (TAB) |
| | `.-.-.` | REPLAY sound (by-ear mode, ENTER) |
| | `........` (`HH`) | clear current letter input (like C) |
| Main menu, shift, radio school | `.-...` (`AS`) | toggle the ether (like M) |
| End of shift | Press after the skip prompt | show QSL early |
| QSL | Dot / dash / hold 2 seconds and release | new shift / menu / station log |

Key each prosign as one group (for example, eight dots without a letter
pause for `HH`). Ctrl+Alt+Q and F11 stay keyboard-only.

### Megohmmeter needle

Same wiring as the original: main coil → **GPIO13** (PWM), pullback coil →
**GPIO12** (PWM), common → **GND**. The bridge drives both at 1 kHz: at rest
the pullback coil holds the needle (0.25); while the key is held in game or
practice the pullback drops and, 50 ms later, the main coil deflects the
needle (`Config.NEEDLE_DEFLECTION`, 0.6). Godot sends `NEEDLE <0..1>` to the
bridge on UDP 5006. `--test` mode swings the needle with the key too.
Pullback strength: `--baseline`; disable the meter: `--no-meter`.

## A shift at the telegraph

The BBS is the frame — the terminal you dialed into; everything inside is a
shift at a telegraph station, and each screen is a step of it. Paper things
(license, telegram form, tape, QSL card, log page) are drawn as paper; the
BBS chrome (frames, menus, status bar) stays text.

1. **Main menu** — under the BBS logo, the station's duty sheet: one typed
   paper form across the screen with two columns. ORDERS: `[S] START
   SHIFT`, `[R] RADIO SCHOOL`, `[L] STATION LOG`, `[D] DISCONNECT` (arrows +
   ENTER or the letter), typed like a form (`[X] START SHIFT ...... S`), the
   selected one ticked in red and explained on the footer line. RECORDS: the
   best operator of each class by words; for TELEGRAPHER, by telegrams
   delivered in a shift ("3 TELEGR."). "- OPEN -" where nobody has played. The
   ether monitor below. Any screen left alone for 90 s (QSL card, log,
   license, radio school - not the menu or a shift) returns to the menu:
   the stand is played by one visitor after another.
2. **License class**, as three paper licenses side by side (LEFT / RIGHT):
   `[N]` NOVICE (easy), `[X]` EXTRA (hard), `[T]` TELEGRAPHER (TELEGRAMS,
   below). The chosen one is lifted, the others dimmed. Each reads at a
   glance: who it's for as a question (NEVER TRIED MORSE? / KNOW THE CODE? /
   LOVE HISTORY?), a sample word the way that class sees it (code under the
   letters or not) - the chosen card sends it in Morse, each letter inked red
   while it sounds - and the same five rows on every card to compare across:
   HINTS, YOU KEY, SHIFT, BONUS, SCORE. ESC or B goes back.
   NOVICE moves up while it goes well: 4 clean words in a row and about
   half the words get 5 letters, 4 more and 6 (a lost word or 2+ errors in
   one word steps back down; banner on each change). NOVICE shows the Morse
   under every letter in play; EXTRA only the current
   letter's code after a miss on it (`_draw_word`). Names:
   `Config.CLASS_NAMES`.
3. **Operator license**: the callsign is typed into a paper license card.
   A callsign that has played before is a *renewal*: welcome back, their best
   in this class shown, and it's the bar for a PERSONAL BEST stamp
   (`GameState.previous_best`); first time in this class, "FIRST SHIFT IN
   EXTRA CLASS".
4. **Key check** (READY): key a dot, then a dash; each is inked on the tape
   (labelled DOT / DASH) with feedback ("THAT WAS A DOT (0.09s) - HOLD
   LONGER"), plus a one-screen "how Morse works". After both, the next press
   starts the shift (`GameController.on_ready_key_release`).
5. **The shift** — the game screen (below). ESC asks for a second ESC.
6. **End of shift**: when time runs out, "END OF SHIFT — the line is closed,
   QRT" over the frozen game screen, totals counting up, QRT SK sent on the
   air, a bar filling for `Config.SHIFT_END_SECONDS`; ENTER / the key skips
   after `SHIFT_END_SKIP_AFTER`. Then the **QSL card**.
7. **LAST CALLERS** is the station log: a ruled paper page with every session
   newest first, and the best operators of one class beside it (TAB cycles
   NOVICE / EXTRA / TELEGRAPHER). Sessions with no words sent aren't logged.

**Adaptive speed** (`autoload/Rhythm.gd`): the line adapts to the operator's
hand. Running averages of their dots, dashes and in-letter gaps set the
dot/dash threshold (midway between their dot and dash, at most 2.5 dots) and
the silence that ends a letter (2.2 in-letter gaps, at least 1.6x the longest
recent one). It starts at `Config`'s fixed 0.32 s / 0.96 s, is seeded by the
key check, and corrects itself on misreads: a letter cut short (keyed less
than the target's code) makes it wait longer, two letters run together
(keyed more, starting with the target's code) makes it wait less.
Big changes show as **QRQ** ("send faster") / **QRS** banners, at most one
per 6 s. The panel shows the keying **SPEED** in WPM (PARIS timing, first
press to last release of each word); the QSL card and the log entry keep the
average. Measured with a bot on the Pi: a fast hand (dot 0.06 s, dash 0.2 s)
went from ~15 words per shift to ~50 (letter pause down to 0.18 s), a slow
one (dot 0.12, dash 0.5) wasn't slowed down. The streak bonus is capped at
+60 s per shift (`max_bonus_total`), or a fast hand's shift never ends.
Practice and the main menu (the easter egg) use the same adaptive timing,
reset on the menu (the next one keying is likely someone else). With no key
check there, a fast hand's dashes can all fall under the starting threshold:
`Rhythm.settle()` re-reads a letter read all dots (or all dashes) by its own
contrast (presses 2.5x apart), and in the radio school a letter of one kind
of element (M, O, T...) by the target - and learns the hand from it.

**TELEGRAMS** (the TELEGRAPHER class under START SHIFT) is a separate mode
(its own table, 120 s shift): instead of random words you key whole historic
messages — the same `Radio.HISTORIC_TRAFFIC` the ether monitor plays — word
by word. The message is on a strip of telegraph-form paper above the word
(sent words in ink, the current one blue); finishing one shows "TELEGRAM
DELIVERED: 1912 TITANIC". A telegram is delivered - counted, rung in and
filed in the archive - when every word was sent with at most 2 errors in all
(`GameController.TELEGRAM_MAX_ERRORS`; more is "TELEGRAM REJECTED"). The
class ranks by telegrams delivered in a shift (`HighScores.points()`).
The transmission log is kept per telegram: one line each (a long one
wraps onto the next, as a teleprinter would), its words typed onto it as
they're sent (a word lost to the clock faint red), then who sent
it and DELIVERED / n ERRORS - REJECTED / n/m WORDS - INCOMPLETE. On the QSL card the word squares and RST give
way to TELEGRAMS YOU SENT: one line each with year, sender, the start of
the text and DELIVERED / n/m WORDS / CUT OFF (the one the shift ended on).
Digits and punctuation (long codes) count as two letters for the word's
time limit, and the Morse hints widen or shrink so long codes never touch.

**RADIO SCHOOL** has three modes, TAB cycles them: by ear (a random
character is only sent as sound, a "?" on screen; key what you heard, ENTER
replays it, after 2 misses the answer is shown; the ether is muted while
in this mode, M still turns it on), free practice (random
characters from the whole code A-Z 0-9, one at a time with its code, the
next four shown, no sound first, the chart shows the whole code) and Koch
lessons. The lessons are on the Koch method: it starts with K and M and
adds the next character of `GameController.KOCH_ORDER` once the last 8 were
keyed at 90%+. Each target is first sent as sound (`Radio.play_cw`, 600 Hz,
distinct from the 700 Hz sidetone) — listen, then key it back. The chart
shows the whole order: learned bright, newest amber, the rest faint.

## Custom telegrams (optional)

Add `telegrams.json` to the Godot user data folder and restart:

| System | Default user data folder |
|---|---|
| Windows | `%APPDATA%\Godot\app_userdata\Morse BBS` |
| macOS | `~/Library/Application Support/Godot/app_userdata/Morse BBS` |
| Linux / Raspberry Pi | `${XDG_DATA_HOME:-$HOME/.local/share}/godot/app_userdata/Morse BBS` |

```json
[
  {"id": "01", "text": "TEST MESSAGE"},
  {"id": "02", "text": "SIGNAL RECEIVED", "featured": true}
]
```

Use unique two-digit string IDs and text in uppercase, with single spaces
between words and only characters from the game's Morse alphabet. Custom
entries join the Telegrapher rotation, not the background ether. When
available, featured entries are preferred in one draw in three. Keep IDs
attached to their messages so archive entries remain valid.

Missing file: only the original catalog is used. Invalid entries are skipped
if at least one entry is valid. An unreadable, malformed, or wholly invalid
file stops startup with an explanation and exit code 78. The kiosk waits for
you to fix or remove the file and restart. Removing the file does not erase
archive entries.

## LinkmeetupBBS touches

- The main menu shows the **Morse BBS logo** (`scripts/MorseBbsLogo.gd`),
  drawn for the game in the style of the LinkmeetupBBS ANSI art that
  bbs.linkmeup.ru sends before login (kept, converted cell-for-cell, in
  `scripts/LinkmeetupLogo.gd`; switch the `Logo` preload in `Main.gd` to
  bring it back): VGA half blocks, letters shaded brass to copper with a
  solid extruded look: a 19th-century telegraph key (after the classic
  engraving) on the left, MORSE / BBS in two lines on the right, and MORSE
  in Morse code underneath.
- The station log screen is called **LAST CALLERS**, like ENiGMA's callers
  list.
- Menus are keyboard-only (arrows + ENTER, or the hotkey letter); the
  telegraph key is for Morse.
- UI palette (`Config.PALETTE`): dim phosphor-green frames, cream text, so
  the logo's own VGA colors lead; green / red are kept for right / wrong.
  All UI colors go through it (nothing hardcoded in `Main.gd` but the logo
  and the paper inks).
- **Ether monitor** under the menu, drawn as a receiver: on the left its
  front panel (a lit tuning dial 7.000-7.040 MHz - the 40 m band's CW
  segment - with the pointer where the receiver is tuned, nudged every
  45-90 s as if the operator touched the knob, with the sound of it (a
  heterodyne whistle gliding over band noise, `Radio.tuning`, on the Ether
  bus); around it the passband, and in it a mark for every station on the
  air, fixed at its spot on the scale (so on a retune the marks slide, and
  drop out past the passband's edges) and lit while its key is down, in
  step with the sound (`Radio._cw_keying`); an analog
  S-meter on the Ether bus; an RX lamp lit while receiving), on the right
  a teleprinter: paper coming up from behind its platen roller, a typebar
  strike per printed character and the paper feeding up a line (lines slide
  up) when a new message starts. Its sounds are kept far under the Morse
  (`PRINT_DB` -14, `LINE_FEED_DB` -12) and are silent with the ether off. The receiver "copies" the historic
  messages `Radio.gd` is sending, letter by letter in step with the audio
  (`Radio.transmission_started`): year, text, and who sent it once it's done;
  with an S-meter on the Ether bus.
- **Easter egg** (`scripts/EasterEgg.gd`, meetup #9 is Back to the Future
  themed): key `88` or `OUTATIME` in Morse on the main menu, with the
  telegraph key or SPACE. The menu shows faint `LINE NOISE:` while it decodes.
  Flux capacitor → 88 MPH → flash → DeLorean time circuits → GREAT SCOTT!
  Any key returns to 2026.
  With music: an original fanfare (`sounds/egg_fanfare.wav`) timed to the
  animation (snare roll and rising swell, a hit on the flash, a short
  theme); a `sounds/easter_egg.ogg|mp3|wav` takes its place if present.
  The ether is muted meanwhile. Hints: the ether monitor's 1955 / 1985
  traffic, and a faint "PS: TIME TRAVELERS KEY 88 ON THE MENU" on the QSL
  card.

## Sound and paper tape

- `autoload/Radio.gd` synthesizes all audio at startup (no sound files):
  a 700 Hz **sidetone** while the key (or SPACE) is down, and the **ether** —
  receiver hiss plus two distant stations sending famous historic radio and
  telegraph messages (Morse 1844, Titanic, Pearl Harbor, Apollo 11, the French
  Navy's last CW, ... — `HISTORIC_TRAFFIC`) through a band-pass bus with slow fading,
  ducked 6 dB during play. **M** toggles the ether. Levels are the
  `*_DB` constants at the top of the file (`TEAR_DB`, `QSL_DB` etc. for the recordings).
- **Machine sounds** are real recordings (`sounds/`, cut from Wikimedia
  Commons, mostly the Work With Sounds museum archive; authors and licenses
  in `sounds/CREDITS.md`, CC BY): the tape threading in when an attempt
  starts (an Edmondson ticket printing machine starting up), the tape cut
  when the shift ends (printing-shop scissors), the QSL card coming out and
  stamped (two ticket-machine cycles + a rubber stamp), and a double signal
  bell when a telegram is delivered whole; a typewriter key click on every
  keypress (not SPACE, the Morse key; pitch varied each time), the carriage
  return on ESC, and a sheet of paper going in when a license class is
  chosen. `Radio.gd` loads them from the
  files at runtime; the `Keep File` import mode preserves the raw WAVs in exports.
- **Telegram archive**: every historic message an operator delivers whole
  is filed under their callsign (`user://telegram_archive.json`, via
  `HighScores.add_to_archive`); 3 times in 4 the next telegram is one they
  haven't collected. Shown on the license on return, in the delivery banner
  ("NEW IN YOUR ARCHIVE (5/18)"), on the QSL card and on the TELEGRAPHER
  class card ("COLLECT ALL 18").
- `scripts/PaperTape.gd` is a Morse register tape on the game and practice
  screens: paper feeds right-to-left past a stylus that inks each press at
  its real length; decoded letters are printed under their marks (green
  right, red wrong, `?` unreadable). It runs from a supply reel on the right
  to a take-up reel on the left, both turning with the feed.
- The CRT **switches on** at startup (dot → glowing line → full picture) and
  **off** on exit (picture → line → dot), via `power_*` uniforms in
  `shaders/overlay.gdshader` tweened by `scripts/Overlay.gd`, with
  synthesized sound from `Radio.gd`: thump + degauss hum + crackle + whoosh
  on, a falling "pew" off (`CRT_DB` sets the level).

## Game and results screens

- **Game screen** is laid out as a telegraph station: an instrument panel
  (SHIFT time bar, SENT, ERRORS, STREAK lamps toward the +10 s bonus), the
  telegram to key (big word, Morse hints, and the word's own burning fuse),
  the receiver tape with a TX lamp lit while the key is down, and a
  TRANSMISSION LOG of every word (sent / lost, time, errors, bonus).
  The log comes from `GameState.transmission_log`.
- **Results** are a QSL card (the postcard radio amateurs exchange to confirm
  a contact), laid out so it reads in order of importance: words sent, big,
  next to a verdict in plain words — NEW STATION RECORD / NEW PERSONAL BEST
  (+N over the last best) / N MORE WORDS TO BEAT YOUR BEST / FIRST SHIFT
  DONE / NO WORDS SENT (with a hint) — and the place on the board with what
  the next place takes ("#4 OF 10 - 2 MORE WORDS FOR #3"; each operator
  counts once, by their best), and the shift's best word (the fastest sent
  clean, in WPM). Then SPEED / ACCURACY / ERRORS / CLASS, one
  square per word, and the radio parts translated: "RST 589 SIGNAL REPORT:
  EASY TO READ, STRONG SIGNAL", "73 = BEST REGARDS". A stamp only when it
  says something (NEW RECORD, PERSONAL BEST, NO QSO). ENTER starts another
  shift with the same callsign and class, L opens the station log, ESC goes
  to the menu.

## Rendering on the Pi

The game renders into a SubViewport (`scenes/Main.tscn`: `Crt` →
`Screen` → `Main`) that only re-renders when something on screen changed;
the CRT shader reads that texture directly (no per-frame screen copy) with
linear filtering, so the curved frame lines stay smooth. Inside, the static
grid (frame, labels, logo) is cached in its own texture and rebuilt only on
a screen change; timers, the word and the Morse input are a separate small
layer. See the comment above `_frame_key()` in `scripts/Main.gd` — anything
drawn on the static grid must be part of that key.

Pi 4, 1024x768 @ 75 Hz: menu 48 → 75 FPS, game 42 → 55, practice 43 → 58.

## What's deliberately left out of this pass

- **Glow on the word letters.** The current word is drawn 2x size with each
  letter's Morse hint centered under it, but without the original's neon glow.
- Cosmetic-only details from the ~2600-line original renderer (per-frame
  random screen-corruption glyphs, the LINKMEETUP ASCII logo, the operator
  waiting spinner; the operator ID card came back as the license) — the structural/functional pieces are
  all here, these are pure decoration and easy to add back incrementally.

## Next steps (suggested)

1. Open it in Godot, play through a full round, sanity-check timings feel
   right (`Config.DIT` etc. match the original exactly, but pygame vs.
   Godot frame timing can still feel different).
2. Tune the key debounce (`--bounce`) and needle strength (`--baseline`,
   `Config.NEEDLE_DEFLECTION`) against the real hardware.
