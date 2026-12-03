# The guard step

One step in the project's browser suite that loads the screens cold and fails on a layout shift. Write it in the suite's own style. The parts below are the ones that made it measure something.

## What the step does

1. **Opens its own context** at each width a fixed shift showed at, 390 × 844 px when only one fits the suite's time, with the session cookie only and no stored settings, and asserts the state it expects, such as the default layout mode. A context that copies another step's storage measures whatever that step left. A shift that needs a stored state, such as another layout mode, gets that state set in the context.
2. **Records from the start of each document** with an init script that sends each entry to the test, so no entry is lost to the browser's buffer or to a navigation:

   ```ts
   const shifts: { line: string; afterPress: boolean }[] = [];

   await context.exposeBinding("reportShift", (_source, value: number, afterPress: boolean, moved: string) => {
     if (value > LIMIT) shifts.push({ line: `${value.toFixed(4)} ${moved}`, afterPress });
   });
   await context.addInitScript(() => {
     new PerformanceObserver((list) => {
       for (const entry of list.getEntries()) {
         const node = entry.sources[0]?.node;
         const moved = node instanceof Element ? node : node?.parentElement;
         reportShift(entry.value, entry.hadRecentInput, moved?.className ?? "");
       }
     }).observe({ type: "layout-shift", buffered: true });
   });
   ```

   TypeScript's DOM types have no `LayoutShift` entry, so type the three fields the script reads.
3. **Throttles through the DevTools Protocol**, because Playwright has no call for it. The values are the Slow 4G profile of Chrome DevTools (`Slow4GConditions` in devtools-frontend `front_end/core/sdk/NetworkManager.ts`):

   ```ts
   const network = await context.newCDPSession(page);

   await network.send("Network.enable");
   await network.send("Network.setCacheDisabled", { cacheDisabled: true });
   await network.send("Network.emulateNetworkConditions", {
     offline: false,
     latency: 562.5,
     downloadThroughput: 180_000,
     uploadThroughput: 84_375,
   });
   ```

4. **Settles each screen** in this order: the content that arrives last is visible, no request has been in flight for 700 ms (above the profile's 562.5 ms of latency), `document.fonts.ready`, two animation frames. Then it takes the entries recorded so far as that screen's. After a press, Playwright's `waitForLoadState("networkidle")` returns at once, because the document reached that state earlier; wait for the element the press's answer draws.
5. **Reads before it presses.** For a flow, it takes the settled screen's entries first, presses, waits for the result of the press, and takes the entries again. An answer from the network arrives after the 562.5 ms of latency, outside the 500 ms that `hadRecentInput` covers, so its shift counts as any other.
6. **Checks the pressed control for a local answer.** A message the page draws without a request, such as a validation error, lands inside the 500 ms and carries the flag. For such a press the step reads the control's `boundingBox()` before the press and after the message shows, and fails when the two differ.
7. **Checks each address it opens**, such as the `href` of the first row against the route's form, so a missing link cannot send the step to the home screen.
8. **Fails on any entry above 0.001 that does not carry the flag** with one line per entry: the screen, the value and the class of the element that moved. The limit drops sub-pixel noise; lower it when a real shift of the project falls under it.

## Accepted entries

Start with none. Add an entry only for a shift that the step's own state shows and that a tracker item holds, and name the item's subject beside it. A shift the step's state cannot show needs no entry; it goes on the list of what the step leaves out.

## Proof

- Copy the step onto the commit before the fixes and run the suite: it fails at the step's assertion and names the shifts that were fixed. A fixed shift the step does not name there is not guarded: add its width, state or press to the step, or put it on the list of what the step leaves out.
- Run the suite 3 times on the fixed commit: 3 passes. A step that passes 2 of 3 is not steady; find the entry that came and went before you raise the limit.
- A mutation covers a screen that had no shift to fix: an init script that inserts a block above the content after a fetch answers must fail the step on that screen.
