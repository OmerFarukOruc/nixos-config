#!/usr/bin/env node
// Records layout shifts on a slow, cold load. Run it with Node 20 or later from the project, which must
// have playwright-core, playwright or @playwright/test installed (npm i -D playwright-core) and its Chromium
// (npx playwright-core install chromium). Videos need Playwright's ffmpeg (npx playwright-core install
// ffmpeg); set video: false to do without. CHROMIUM_PATH names another Chromium. frames and the videos of
// compare need an ffmpeg on the PATH.
//
//   node shifts.mjs run <config> <label> [runs] [first]
//       measures every screen at every width, runs times, into <out>/<label>-<n>/ for n from first (1 by
//       default): report.md, report.json, and a video and an end picture per screen. Then it writes
//       <out>/<label>-summary.md over every <label>-<n> folder there is, so 3 calls with first 1, 2 and 3
//       make one summary. SHIFTS_ONLY=<regular expression> measures only the screens whose name matches.
//       Exit 1 when a screen did not finish.
//   node shifts.mjs frames <config> <label>
//       writes the picture just before and just after each entry of the label's first run to
//       <out>/<label>-<n>/frames/.
//   node shifts.mjs compare <config> <before> <after>
//       prints, per screen and width, the largest total of each label over its runs and the number of
//       entries within 500 ms of a press, and writes <out>/compare/<screen>-<width>.mp4 side by side.
//       Exit 1 when a screen did not finish or is missing on one side.
//
// The red outlines in a video and in the pictures are drawn by this script around what moved.
//
// The config is a module whose default export is:
//   {
//     baseURL: "http://localhost:3000",
//     out: "out/layout-shift",              // default; keep it out of git
//     storageState: "out/session.json",     // optional: a file path or a Playwright storage state object
//     widths: { phone: [390, 844], desktop: [1440, 900] },   // default; a width is a viewport only
//     context: {},                          // optional, more options for browser.newContext, such as
//                                           // hasTouch, isMobile or permissions
//     video: true,                          // default
//     screens: [
//       {
//         name: "library",                  // unique, also after lowercasing and dropping punctuation
//         path: "/",
//         storageState: ...,                // optional, replaces the one above for this screen
//         ready: async (page) => {},        // wait for the content that arrives last
//         steps: async (page, { phone, settle }) => {},   // optional presses; await settle() after each
//       },                                  // press: it waits until no request has been in flight for
//     ],                                    // 700 ms, then for the fonts and two frames
//   }
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, readdirSync, renameSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const SLOW_4G = { offline: false, latency: 562.5, downloadThroughput: 180_000, uploadThroughput: 84_375 };
const WIDTHS = { phone: [390, 844], desktop: [1440, 900] };
const QUIET_PAST_LATENCY_MS = 700;
const SETTLE_LIMIT_MS = 30_000;
const PHONE_BELOW_PX = 600;
const USAGE =
  "usage: shifts.mjs run <config> <label> [runs] [first] | frames <config> <label> | compare <config> <before> <after>\n";

function chromium() {
  const fromProject = createRequire(join(process.cwd(), "package.json"));

  for (const name of ["playwright-core", "playwright", "@playwright/test"]) {
    try {
      return fromProject(name).chromium;
    } catch (error) {
      if (error.code !== "MODULE_NOT_FOUND") throw error;
    }
  }

  throw new Error("No Playwright in this project. Run: npm i -D playwright-core");
}

const slug = (text) => text.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");

async function load(file) {
  const config = { out: "out/layout-shift", widths: WIDTHS, video: true, ...(await import(pathToFileURL(resolve(file)).href)).default };
  const only = process.env.SHIFTS_ONLY ? new RegExp(process.env.SHIFTS_ONLY) : null;
  const slugs = new Set();

  for (const screen of config.screens) {
    const short = slug(screen.name);

    if (short === "" || slugs.has(short)) throw new Error("Screen names must be unique after lowercasing and dropping punctuation: " + screen.name);
    slugs.add(short);
  }

  return { ...config, screens: config.screens.filter((screen) => !only || only.test(screen.name)) };
}

function record() {
  const outlined = new WeakMap();
  const box = (rect) => [rect.x, rect.y, rect.width, rect.height].map(Math.round);
  const named = (element) =>
    element.tagName.toLowerCase() +
    (element.id ? "#" + element.id : "") +
    (typeof element.className === "string" && element.className.trim()
      ? "." + element.className.trim().split(/\s+/).join(".")
      : "");
  const outline = (element) => {
    const held = outlined.get(element) ?? { before: element.style.outline };

    clearTimeout(held.timer);
    element.style.outline = "3px solid red";
    held.timer = setTimeout(() => {
      element.style.outline = held.before;
      outlined.delete(element);
    }, 700);
    outlined.set(element, held);
  };
  const send = (entries) =>
    Promise.all(
      entries.map((entry) =>
        window.reportLayoutShift({
          value: entry.value,
          at: Math.round(entry.startTime),
          afterPress: entry.hadRecentInput,
          moved: entry.sources.map((source) => {
            const element = source.node instanceof Element ? source.node : source.node?.parentElement;

            if (element instanceof HTMLElement) outline(element);

            return {
              element: element ? named(element) : "(removed)",
              from: box(source.previousRect),
              to: box(source.currentRect),
            };
          }),
        }),
      ),
    );
  const observer = new PerformanceObserver((list) => {
    send(list.getEntries());
  });

  observer.observe({ type: "layout-shift", buffered: true });
  window.flushLayoutShifts = () => send(observer.takeRecords());
}

function quietAfter(context) {
  const inFlight = new Set();
  let last = Date.now();

  context.on("request", (request) => {
    inFlight.add(request);
    last = Date.now();
  });
  for (const ended of ["requestfinished", "requestfailed"]) {
    context.on(ended, (request) => {
      inFlight.delete(request);
      last = Date.now();
    });
  }

  return async () => {
    const limit = Date.now() + SETTLE_LIMIT_MS;

    while (Date.now() < limit && (inFlight.size > 0 || Date.now() - last < QUIET_PAST_LATENCY_MS)) {
      await new Promise((later) => setTimeout(later, 50));
    }
  };
}

async function settle(page, quiet, ready) {
  if (ready) await ready(page);
  await quiet();
  await page.evaluate(async () => {
    await document.fonts.ready;
    await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
    await window.flushLayoutShifts?.();
  });
}

async function throttle(context, page) {
  const network = await context.newCDPSession(page);

  await network.send("Network.enable");
  await network.send("Network.setCacheDisabled", { cacheDisabled: true });
  await network.send("Network.emulateNetworkConditions", SLOW_4G);
}

async function measure(browser, config, screen, widthName, folder) {
  const [width, height] = config.widths[widthName];
  const file = slug(screen.name) + "-" + widthName;
  const result = { name: screen.name, width: widthName, path: screen.path, load: [], steps: [] };
  const seen = [];
  let phase = "load";
  let context;
  let page;

  try {
    context = await browser.newContext({
      baseURL: config.baseURL,
      viewport: { width, height },
      storageState: screen.storageState ?? config.storageState,
      recordVideo: config.video ? { dir: folder, size: { width, height } } : undefined,
      ...config.context,
    });

    const quiet = quietAfter(context);
    let started = Date.now();

    await context.exposeBinding("reportLayoutShift", (_source, shift) => {
      seen.push({ ...shift, videoMs: Date.now() - started });
    });
    await context.addInitScript(record);
    page = await context.newPage();
    started = Date.now();
    await throttle(context, page);
    context.on("page", (popup) => {
      throttle(context, popup).catch(() => {});
    });
    await page.goto(screen.path);
    await settle(page, quiet, screen.ready);
    result.load = seen.splice(0);
    if (screen.steps) {
      phase = "steps";
      await screen.steps(page, { phone: width < PHONE_BELOW_PX, settle: () => settle(page, quiet) });
      await settle(page, quiet);
      result.steps = seen.splice(0);
    }
    await page.screenshot({ path: join(folder, file + ".png") });
    result.picture = file + ".png";
  } catch (error) {
    result.failure = phase + ": " + String(error.message).split("\n")[0];
    result[phase].push(...seen.splice(0));
  }

  await context?.close();

  const video = await page?.video()?.path();

  if (video && existsSync(video)) {
    result.video = file + ".webm";
    renameSync(video, join(folder, result.video));
  }

  return result;
}

const counted = (shifts) => shifts.filter((shift) => !shift.afterPress);
const entries = (result) => [...result.load, ...result.steps];
const total = (result) => counted(entries(result)).reduce((sum, shift) => sum + shift.value, 0);
const place = (moved) => moved.element + " " + JSON.stringify(moved.from) + " to " + JSON.stringify(moved.to);
const unfinished = (result) => (result.failure ? " (did not finish)" : "");

function reportOf(label, results) {
  const lines = ["# Layout shifts: " + label, "", "| Screen | Width | Total | Entries | Within 500 ms of a press |", "| --- | --- | --- | --- | --- |"];
  const ranked = results.toSorted((one, other) => total(other) - total(one));

  for (const result of ranked) {
    const all = entries(result);

    lines.push("| " + [result.name, result.width, total(result).toFixed(4) + unfinished(result), counted(all).length, all.length - counted(all).length].join(" | ") + " |");
  }

  for (const result of ranked) {
    const all = [...result.load.map((shift) => ["load", shift]), ...result.steps.map((shift) => ["steps", shift])];

    if (all.length === 0 && !result.failure) continue;
    lines.push("", "## " + result.name + " at " + result.width + (result.video ? " (" + result.video + ")" : ""));
    if (result.failure) lines.push("", "Did not finish, " + result.failure);
    for (const [phase, shift] of all) {
      lines.push("", "- " + shift.value.toFixed(4) + " at " + shift.at + " ms, " + phase + (shift.afterPress ? ", within 500 ms of a press" : ""));
      for (const moved of shift.moved) lines.push("  - " + place(moved));
    }
  }

  return lines.join("\n") + "\n";
}

function everyRun(out, label) {
  if (!existsSync(out)) return [];

  return readdirSync(out)
    .filter((name) => name.startsWith(label + "-") && /^\d+$/.test(name.slice(label.length + 1)))
    .map((name) => ({ number: Number(name.slice(label.length + 1)), folder: join(out, name) }))
    .filter((run) => existsSync(join(run.folder, "report.json")))
    .toSorted((one, other) => one.number - other.number)
    .map((run) => ({ ...run, results: JSON.parse(readFileSync(join(run.folder, "report.json"), "utf8")) }));
}

function summaryOf(label, runs) {
  const seenIn = new Map();
  const near = (rect) => (rect ? rect.slice(0, 2).map((edge) => Math.round(edge / 8) * 8).join(",") : "");

  for (const run of runs) {
    for (const result of run.results) {
      for (const [phase, shifts] of [["load", result.load], ["steps", result.steps]]) {
        for (const shift of shifts) {
          const first = shift.moved[0];
          const key = [shift.afterPress ? "press" : "counted", result.name, result.width, phase, first ? first.element + " from " + near(first.from) : "(none)"].join(" | ");
          const entry = seenIn.get(key) ?? { runs: new Set(), largest: 0 };

          entry.runs.add(run.number);
          entry.largest = Math.max(entry.largest, shift.value);
          seenIn.set(key, entry);
        }
      }
    }
  }

  const rows = (kind) =>
    [...seenIn]
      .filter(([key]) => key.startsWith(kind + " | "))
      .toSorted((one, other) => other[1].largest - one[1].largest)
      .map(([key, entry]) => "| " + key.slice(kind.length + 3) + " | " + entry.runs.size + " of " + runs.length + " | " + entry.largest.toFixed(4) + " |");
  const head = ["| Screen | Width | Phase | First element that moved, and from where | Runs | Largest |", "| --- | --- | --- | --- | --- | --- |"];
  const failures = runs.flatMap((run) => run.results.filter((result) => result.failure).map((result) => "- run " + run.number + ", " + result.name + " at " + result.width + ", " + result.failure));

  return [
    "# Layout shifts: " + label + ", runs: " + runs.map((run) => run.number).join(", "),
    "",
    ...head,
    ...rows("counted"),
    "",
    "## Within 500 ms of a press: judge each by what the press asked for",
    "",
    ...head,
    ...rows("press"),
    ...(failures.length > 0 ? ["", "Did not finish:", ...failures] : []),
    "",
  ].join("\n");
}

async function run(file, label, count, first) {
  const config = await load(file);
  const browser = await chromium().launch({
    ignoreDefaultArgs: ["--hide-scrollbars"],
    executablePath: process.env.CHROMIUM_PATH || undefined,
  });
  let failed = false;

  try {
    for (let number = first; number < first + count; number += 1) {
      const folder = join(config.out, label + "-" + number);
      const results = [];

      mkdirSync(folder, { recursive: true });
      for (const widthName of Object.keys(config.widths)) {
        for (const screen of config.screens) {
          results.push(await measure(browser, config, screen, widthName, folder));
          writeFileSync(join(folder, "report.json"), JSON.stringify(results, null, 2));
        }
      }
      writeFileSync(join(folder, "report.md"), reportOf(label + "-" + number, results));
      failed ||= results.some((result) => result.failure);
    }
  } finally {
    await browser.close();
  }

  const summary = summaryOf(label, everyRun(config.out, label));

  writeFileSync(join(config.out, label + "-summary.md"), summary);
  process.stdout.write(summary);
  if (failed) process.exitCode = 1;
}

function ffmpeg(args, written) {
  const done = spawnSync("ffmpeg", ["-y", "-loglevel", "error", ...args, written]);

  return done.status === 0 && existsSync(written);
}

function frames(out, label) {
  const [first] = everyRun(out, label);

  if (!first) throw new Error("No run of " + label + " in " + out);
  if (spawnSync("ffmpeg", ["-version"]).status !== 0) throw new Error("frames needs ffmpeg on the PATH; the end picture of each screen is in " + first.folder);
  mkdirSync(join(first.folder, "frames"), { recursive: true });

  const cuts = first.results
    .filter((result) => result.video)
    .flatMap((result) =>
      entries(result).flatMap((shift, index) =>
        [["before", shift.videoMs - 150], ["after", shift.videoMs + 300]].map(([side, ms]) =>
          ffmpeg(
            ["-ss", (Math.max(ms, 0) / 1000).toFixed(2), "-i", join(first.folder, result.video), "-frames:v", "1"],
            join(first.folder, "frames", result.video.replace(/\.webm$/, "") + "-" + (index + 1) + "-" + side + ".png"),
          ),
        ),
      ),
    );
  const missing = cuts.filter((written) => !written).length;

  process.stdout.write(cuts.length - missing + " pictures are in " + join(first.folder, "frames") + ", named <video>-<entry>-before.png and -after.png; " + missing + " could not be cut.\n");
  if (missing > 0) process.exitCode = 1;
}

function compare(out, before, after) {
  const sides = [before, after].map((label) => everyRun(out, label));
  const keyOf = (result) => result.name + " | " + result.width;
  const keys = [...new Set(sides.flatMap((runs) => runs.flatMap((run) => run.results.map(keyOf))))];
  const hasFfmpeg = spawnSync("ffmpeg", ["-version"]).status === 0;
  const lines = ["| Screen | Width | " + before + " | " + after + " | " + before + ", within a press | " + after + ", within a press |", "| --- | --- | --- | --- | --- | --- |"];
  let incomplete = sides.some((runs) => runs.length === 0);

  if (hasFfmpeg) mkdirSync(join(out, "compare"), { recursive: true });
  for (const key of keys) {
    const found = sides.map((runs) => runs.flatMap((run) => run.results.filter((result) => keyOf(result) === key).map((result) => ({ ...result, folder: run.folder }))));
    const totals = found.map((results) => (results.length === 0 ? "not run" : Math.max(...results.map(total)).toFixed(4) + (results.some((result) => result.failure) ? " (did not finish)" : "")));
    const pressed = found.map((results) => (results.length === 0 ? "" : Math.max(...results.map((result) => entries(result).length - counted(entries(result)).length))));
    const [old, fresh] = found.map((results) => results.find((result) => result.video));

    incomplete ||= found.some((results) => results.length === 0 || results.some((result) => result.failure));
    lines.push("| " + [key, ...totals, ...pressed].join(" | ") + " |");
    if (hasFfmpeg && old && fresh && !ffmpeg(["-i", join(old.folder, old.video), "-i", join(fresh.folder, fresh.video), "-filter_complex", "hstack=inputs=2"], join(out, "compare", old.video.replace(/\.webm$/, ".mp4")))) {
      lines.push("| " + key + " | no side-by-side video: ffmpeg failed | | | |");
    }
  }
  process.stdout.write(lines.join("\n") + "\n" + (hasFfmpeg ? "" : "No ffmpeg on the PATH: no side-by-side videos.\n"));
  if (incomplete) process.exitCode = 1;
}

function whole(text, otherwise) {
  const number = text === undefined ? otherwise : Number(text);

  if (!Number.isInteger(number) || number < 1) {
    process.stderr.write(USAGE);
    process.exit(2);
  }

  return number;
}

const [command, first, second, third, fourth] = process.argv.slice(2);

if (command === "run" && first && second) await run(first, second, whole(third, 1), whole(fourth, 1));
else if (command === "frames" && first && second) frames((await load(first)).out, second);
else if (command === "compare" && first && second && third) compare((await load(first)).out, second, third);
else {
  process.stderr.write(USAGE);
  process.exitCode = 2;
}
