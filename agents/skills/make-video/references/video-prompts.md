# Video prompts

Rules for the shot prompt of any video generator, from takes that failed or passed. The prompt review before the pilot checks each prompt against this list.

- **Start picture first.** When the first frame of a shot is known, draw it from the approved masters and generate from it; use loose references only for a shot whose first frame is free. Eight of nine shots first made from references had to be made again from a start picture, and those retakes cost 183 of the run's 807 credits.
- **Split at a change of state.** A shot in which the subject falls, rolls and lands in mud failed in five takes; as three short shots, each with its own start picture and the last with an end picture, it worked. Where the subject changes state, end the shot and start the next from a picture of the new state. A change of expression is a change of state too: a 10 s take from a start picture alone barely moved a man's face, and the same shot with an end picture of the changed face read at once.
- **Whole bodies.** A close-up of a hand or foot says where the rest of the body is, such as "his arm runs off the left edge to the patient lying in the bed". A hand drawn on a bed without that line came out with no body.
- **Room for big heads.** In a caricature style with big heads, a man getting into a car seen from outside pushed his head through the roof once he sat, in both takes. End such a shot as he steps in, or film the seat from inside the car.
- **One continuous shot.** Describe one camera setup and one move. A prompt with two places or two times invites a cut inside the take, which `check-take.sh` reports as a hard cut.
- **Action sized to the length.** One main beat per 5 to 7 s. A take that must also walk, turn and react in 6 s drops a beat.
- **Colours read off the approved picture.** Describe each character with the colours of the approved master, not of the first idea. A cat approved as warm grey-brown was described as "smoke-grey", and his fur drifted grey from take to take.
- **Inputs by order.** Name each attached image by its place in the attach order and its role: "Image 1 is the woman, Image 2 is the office, Image 3 is the lantern." Repeat the role words in the action.
- **No readable text.** Generators misspell text, so screens and papers face away or stay out of focus, and every text the viewer reads goes on a text card.
- **Every sound named.** List each sound the take should have, such as rain, a door or a chime, with its moment. When the take needs none, write "no music, no speech", because a generator adds music by default. The pilot gate asks the user to confirm each named sound by ear.
- **What changes and what stays.** Name what must change during the shot, such as a lamp going off, and what must stay, such as the object's shape and colour, so the end of the take still matches the next scene.
- **Read the prompt file back** after each edit and before each paid take, and send the file's text, not a copy from memory.
