#!/usr/bin/env node
const {createServer} = require('node:http');
const {readFile, mkdir, writeFile} = require('node:fs/promises');
const {spawn} = require('node:child_process');
const {once} = require('node:events');
const path = require('node:path');
const puppeteer = require('puppeteer-core');

const [mode, layout, storyboard, captureDir, outDir, ...times] = process.argv.slice(2);
const formats = {
  landscape: {width: 1920, height: 1080, fps: 60},
};
if (!['stills', 'video'].includes(mode) || !formats[layout] || !storyboard || !captureDir || !outDir) {
  console.error('Usage: render.cjs stills|video landscape STORYBOARD CAPTURE_DIR OUT_DIR [SECONDS ...]');
  process.exit(2);
}
const root = path.resolve(__dirname, '..');
const brand = path.resolve(root, '../../../docs/static');
const chrome = process.env.CHROME_BIN || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const types = {'.html': 'text/html', '.json': 'application/json', '.png': 'image/png', '.css': 'text/css', '.woff2': 'font/woff2'};

function resolvePath(url) {
  if (url === '/film.html') return path.join(root, 'film.html');
  if (url === '/storyboard') return path.resolve(storyboard);
  const capture = url.match(/^\/capture\/(terminal\.json|[a-z0-9-]+(?:\.png|\/(?:index\.html|field\.css)))$/);
  if (capture) return path.resolve(captureDir, capture[1]);
  const asset = url.match(/^\/brand\/(hwaro\.png|fonts\/[a-zA-Z0-9-]+\.woff2)$/);
  if (asset) return path.join(brand, asset[1]);
}

async function render() {
  const board = JSON.parse(await readFile(storyboard, 'utf8'));
  const format = formats[layout];
  const server = createServer(async (req, res) => {
    const file = resolvePath(req.url);
    try {
      if (!file) throw new Error('Unknown file');
      const data = await readFile(file);
      res.writeHead(200, {'Content-Type': types[path.extname(file)]});
      res.end(data);
    } catch {
      res.writeHead(404).end();
    }
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const url = 'http://127.0.0.1:' + server.address().port;
  await mkdir(outDir, {recursive: true});
  let browser;
  try {
    browser = await puppeteer.launch({executablePath: chrome, headless: true, args: ['--hide-scrollbars', '--force-color-profile=srgb']});
    const demo = await browser.newPage();
    await demo.setViewport({width: 850, height: 467, deviceScaleFactor: 1});
    const states = new Set(board.scenes.flatMap(scene => scene.frames?.map(frame => frame.id) ?? []));
    for (const state of states) {
      const response = await demo.goto(url + '/capture/' + state + '/index.html', {waitUntil: 'networkidle0'});
      if (!response.ok()) throw new Error('Could not load built demo page: ' + state);
      await demo.screenshot({path: path.resolve(captureDir, state + '.png')});
    }
    await demo.close();

    const page = await browser.newPage();
    const errors = [];
    page.on('pageerror', error => errors.push(error));
    await page.setViewport({width: format.width, height: format.height, deviceScaleFactor: 1});
    await page.goto(url + '/film.html', {waitUntil: 'load'});
    await page.evaluate(() => window.ready);
    const shot = async t => {
      await page.evaluate(t => window.seek(t), t);
      if (errors.length) throw errors[0];
      return page.screenshot({type: 'png', optimizeForSpeed: true});
    };
    if (mode === 'stills') {
      for (const arg of times) {
        const t = Number(arg);
        if (!Number.isFinite(t) || t < 0 || t >= board.duration) throw new Error('Invalid still: ' + arg);
        await writeFile(path.join(outDir, layout + '-' + t.toFixed(2) + '.png'), await shot(t));
      }
      return;
    }

    const fps = format.fps;
    const file = path.join(outDir, 'hwaro-' + board.version + '-' + layout + '.mp4');
    const audio = path.join(outDir, 'hwaro-' + board.version + '.wav');
    const soundtrack = spawn('python3', [path.join(__dirname, 'soundtrack.py'), storyboard, audio], {stdio: 'inherit'});
    const [audioCode] = await once(soundtrack, 'close');
    if (audioCode !== 0) throw new Error('Soundtrack generation exited ' + audioCode);
    const encoder = spawn('ffmpeg', [
      '-nostdin', '-y', '-loglevel', 'error', '-f', 'image2pipe', '-framerate', String(fps), '-c:v', 'png', '-i', '-',
      '-i', audio, '-map', '0:v:0', '-map', '1:a:0', '-c:a', 'aac', '-b:a', '192k',
      '-vf', 'scale=in_range=full:out_range=tv:out_color_matrix=bt709,format=yuv420p',
      '-c:v', 'libx264', '-preset', 'fast', '-crf', '16', '-colorspace', 'bt709',
      '-color_primaries', 'bt709', '-color_trc', 'bt709', '-movflags', '+faststart', file,
    ], {stdio: ['pipe', 'inherit', 'inherit']});
    const encoderDone = once(encoder, 'close');
    let pipeError;
    encoder.stdin.on('error', error => { pipeError = error; });
    try {
      for (let i = 0; i < Math.round(board.duration * fps); i++) {
        const time = i / fps;
        const frame = await shot(time);
        if (pipeError) throw pipeError;
        await new Promise((resolve, reject) => encoder.stdin.write(frame, error => error ? reject(error) : resolve()));
        if (i % (fps * 5) === 0) console.log(layout + ' ' + time.toFixed(0) + '/' + board.duration + 's');
      }
    } finally {
      encoder.stdin.end();
    }
    const [code] = await encoderDone;
    if (code !== 0) throw new Error('FFmpeg exited ' + code);
    console.log(file);
  } finally {
    if (browser) await browser.close();
    server.close();
  }
}

render().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
