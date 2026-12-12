# Video prompts

Rules for the shot prompt of any video generator, from takes that failed or passed. The prompt review before the pilot checks each prompt against this list.

- **One continuous shot.** Describe one camera setup and one move. A prompt with two places or two times invites a cut inside the take, which `check-take.sh` reports as a hard cut.
- **Action sized to the length.** One main beat per 5 to 7 s. A take that must also walk, turn and react in 6 s drops a beat.
- **Inputs by order.** Name each attached image by its place in the attach order and its role: "Image 1 is the woman, Image 2 is the office, Image 3 is the lantern." Repeat the role words in the action.
- **No readable text.** Generators misspell text, so screens and papers face away or stay out of focus, and every text the viewer reads goes on a text card.
- **Every sound named.** List each sound the take should have, such as rain, a door or a chime, with its moment. When the take needs none, write "no music, no speech", because a generator adds music by default. The pilot gate asks the user to confirm each named sound by ear.
- **What changes and what stays.** Name what must change during the shot, such as a lamp going off, and what must stay, such as the object's shape and colour, so the end of the take still matches the next scene.
- **Read the prompt file back** after each edit and before each paid take, and send the file's text, not a copy from memory.
