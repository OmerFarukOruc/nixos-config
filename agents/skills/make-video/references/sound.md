# Sound

How to make the music, find the effects and set the levels of a film whose clips carry their own sound. Measured on 2026-12-19 in a 91 s vertical film of 20 clips with instrumental Lyria 4 music and CC0 effects, and on 2026-12-20 in a 43 s film with a sung rap track.

## Listening without ears

Run `scripts/hear.py <file>...` on takes and builds. For each second it prints the level and the sounds a model names (Meow, Growling, Splash, Music, Speech), then the words in any second that scores as speech. Use it to confirm each sound a shot card asks for, and to find speech a generator added. Its words are only as good as the speech score beside them: a cat's cry came out as Korean syllables at a speech score of 0.29. `hear.py --levels <clip> <music>` prints both levels per second and their difference. The user's ears still confirm what the shot cards prompt, at the pilot gate and the final gate.

## Music

- Make the music after the first rough cut, when the scene times are known. A track made before the cut did not go quiet where the story did. The pilot's track only proves the route and the level.
- When the user gives a track they like, describe its style in words: send the audio to a Gemini model (`POST .../v1beta/models/gemini-3.8-flash:generateContent` with the file inline; about $0.01 a track on 2026-12-20) and ask for tempo, key, instruments, beat, vocal style and mix, then write those into the prompt without the artist's or the track's name. Keep a downloaded reference in scratch and delete it after.
- Ask for timed sections, one line each, with the instruments and the mood: `[0:48 - 0:59] Near silence: only one very quiet, low tremolo note, no melody, no drums.` Ask for the whole length plus a few seconds, and for a track without voice say "Instrumental only, no vocals, no choir, no spoken words". An instrumental track kept its section times within about 1 s. With vocals, the beat dropped 5 to 7 s later than asked while the model's own section plan still showed the asked times, so find where each section starts from the level jump in `hear.py --levels <track>` before you set the Sounds table.
- Lyria 4 may change sung words and skip a verse even when told to keep them: check the words by ear or with `hear.py`, and tell the user what differs.
- Check the first seconds of each track with `hear.py --levels`. Two of two tracks whose prompt opened with a 4 s section began with 4 s of silence, the second although its prompt asked for a note at 0:00 (2026-12-27). Start the film's music later on purpose, or skip the silence with the Sounds table's Offset, which also moves every later section earlier.
- Make two or three versions and pick by ear and by `hear.py --levels`: the quiet sections must measure quiet.
- Line a big hit up with its moment by splitting the track into rows of the plan's Sounds table, each with its own Offset into the file, so a later part starts where the hit lands. Music in the Sounds table replaces the Build table's music file: set Build `music` to `sounds`, so the track does not play twice and the checks treat the film as one with music.
- Lyria 4 ([model page](https://aistudio.google.com/docs/models/lyria-4)) makes tracks of about 45 s to 5 min, so cut a track for a shorter film. The page also describes editing a track with `previous_interaction_id` and an instrumental audio reference for the style; neither was tested in a run of this skill.
- Lyria 4 through the Gemini API: `POST https://generativelanguage.googleapis.com/v1beta/interactions` with the headers `x-goog-api-key` and `Api-Revision: 2026-05-20` and the body `{"model": "lyria-4", "input": "<prompt>"}`. The answer's `.steps[]` of type `model_output` hold the MP3 as base64 in a content item of type `audio` and the model's own section plan in one of type `text`; keep both beside the prompt in `audio/`. A track cost $0.10 and took 25 to 60 s. Send the key through stdin, such as `curl -H @-`, never as an argument.

## Effects and ambience

- The clips' own sound comes first: a generator that is asked for each sound in the shot prompt makes most of them in time with the picture.
- Fill the gaps with CC0 sounds from Freesound (`https://freesound.org/search/?q=<words>&f=license:"Creative Commons 0"`) or BigSoundBank. Read the licence on each sound's own page, because a search filter can be wrong, and write the page, author and licence into `manifest.md`. Freesound's HQ preview MP3 downloads without an account and is good enough under music.
- An ambience bed, such as birds in a forest, under the scenes of one place makes cuts between takes sound like one place.

## Levels

These worked for a film for phones; treat them as a start and check them by ear.

- Even out the clips first with the Scenes table's Gain column. The takes' own sound ranged from −15 to −40 dB mean.
- Give the music and the ambience Duck "yes" in the Sounds table, so they dip while the clips are loud.
- Keep the characters' sounds at or above the music, second by second (`hear.py --levels` on the build against the music file).
- Set `loudness` to `-14` in the Build table for phones and social apps; `check-export.sh` fails a peak above −1 dBFS.
