---
name: release-film
description: Create or recut a Hwaro release video or social teaser from real CLI and built-site captures, using the docs landing page's pixel hearth and type. Use when asked for a Hwaro launch film, release demo, or social video.
---

# Hwaro release film

Use the v1.2.0 film as the worked example. The renderer uses Hwaro's flame, Geist, Geist Mono, and Silkscreen from `docs/static/`. The ember field and panels follow `docs/templates/index.html` and `docs/static/assets/css/07-landing.css`. Give each feature a composition that shows its result. In the example, scheduled builds land side by side, the redirect check updates in place, and the two Pages targets enter after the deployment steps.

## Plan and capture

1. Read the release and previous release entries in `CHANGELOG.md`. Confirm the commands and behavior in the current docs and build the Hwaro version being filmed. Pick two or three features whose results can be shown, and give each a short headline. Write the cards for viewers watching on mute.
2. Use a disposable local project with fixed dates and example content. Capture a command's actual stdout, stderr, and exit status, or the browser view of real built HTML. For remote deployment, use a real dry run of a disposable project. Keep the dry-run command visible so the viewer can identify the result. Normalize scratch paths and wrap long lines for legibility.
3. Add a JSON storyboard under `storyboards/`. Use `1.2.0.json` as the example. Scene start times are absolute seconds, starting at 0. Reveal times and sound cues are seconds from the start of each scene. A terminal shot references an entry in the capture directory's `terminal.json` with `command`, `output`, and `exit`. A browser shot references a subdirectory such as `before/index.html` containing built HTML and an optional sibling `field.css`. Keep the supporting caption tied to the result shown.

## Render

Run from the repository root. The example assumes a built `bin/hwaro`, Python 3, Node.js, Chrome, and FFmpeg with libx264. On non-macOS hosts, set `CHROME_BIN` to the Chrome executable.

```sh
film_work=$(mktemp -d)
film_skill=.github/skills/release-film
npm install --prefix "$film_work" puppeteer-core@24 --no-audit --no-fund
export NODE_PATH="$film_work/node_modules"
python3 "$film_skill/scripts/capture.py" bin/hwaro "$film_work/capture"
film_board="$film_skill/storyboards/1.2.0.json"

node "$film_skill/scripts/render.cjs" stills landscape "$film_board" "$film_work/capture" "$film_work/stills" 1.6 3.75 6.4 9.7 13.2 15.7 20 22.8 25.9
node "$film_skill/scripts/render.cjs" video landscape "$film_board" "$film_work/capture" "$film_work/out"
```

The landscape renderer exports a fast-start H.264 MP4 at 1920×1080 and 60 fps. Chrome composites the captures. `soundtrack.py` synthesizes a stereo soundtrack using the storyboard's tempo and cue times. Keep the captions and visible command results complete for playback on mute.

## Check and deliver

- Inspect a still from every title, result, list, and end card, plus frames inside the transitions and reveals. Check readability at feed size and allow more time for shots with output that viewers need to read.
- Inspect extracted frames from the final MP4 and use `ffprobe` to check duration and stream formats. Decode the full file to check stream integrity. Describe the verification actually performed, including when pacing was checked through sampled frames.
- Deliver the MP4 and the browser stills and command transcripts used. Keep output files outside version control. Store the release's storyboard and reusable scripts here when the workflow should be run again.
