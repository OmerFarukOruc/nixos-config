# Back

The user has returned. Merge the night into one list they can act on in minutes.

1. **Collect.** Take each `~/handoffs/away-*/` folder that holds no `returned` file and read every night file in it. `~/handoffs` is local to this host, so name the host in the list and say that a session left on another host needs `away back` there.
2. **Close.** Write the current UTC time (`date -u +%FT%TZ`) into a file named `returned` in each of those folders. A session that still runs reads that file before its next item and finishes, and the next departure starts a new night.
3. **Find the sessions that did not finish.** A night file with `Finished: no` did not finish. Give its `Goal` and `Updated` fields and its items that are not `done`, `killed` or `waiting`. `unarmed` means nothing restarted it. An old `Updated` time may mean a pause: name that time, and name a cause, such as a usage limit, only when the file or the session records one. Such a session writes its Report after this list; name the path of its night file.
4. **Sweep.** Run one sweep for each different repository whose `Repository` line names a profile: read the profile and run its Sweep section, from the earliest `Left` among the night files that name the repository to now. Save the result in the night folder as `sweep-<the last two parts of the repository's path, joined with a hyphen>.md`, with the end time on its first line. When that file exists, read it and run nothing. When the profile has no Sweep section, say so in the list.
5. **Print one list**, in this order, leaving out an empty section. `<n>` counts the Landed entries, and `<Cap>` is the night files' `Cap`:

   ```text
   Night <folder>, host <host>: <n> sessions, left <earliest Left>, back <now>

   Needs you              each prepared step, with its session and item
   Not finished           each such session: Goal, Updated, items left, night file
   Landed (<n> of <Cap>)  change, checks, measure
   Open changes           change, checks, why it did not land
   Done without a change  item, result, check
   Killed                 experiment and reason
   Decisions made alone   decision, trade-off, how to reverse
   Unfinished             item, state reached, next step
   Fired while away       the sweep's findings in the profile's classes, to the sweep's end time
   ```

6. **Corrections.** When the user reverses a decision from the list, turn it into a rule for the next night: use the caller's retro skill when it has one, else propose the rule text and where it belongs.
