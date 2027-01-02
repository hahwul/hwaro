// The image is also the fallback when canvas or pixel sampling is unavailable.
(function () {
    const hearth = document.querySelector('.hearth');
    if (!hearth) return;
    const image = hearth.querySelector('img');
    const canvas = hearth.querySelector('canvas');
    const toggle = hearth.querySelector('button');
    const ctx = canvas.getContext('2d', { alpha: false });
    if (!ctx) return;

    function start() {
        if (!image.naturalWidth) return;
        const size = canvas.width;
        ctx.drawImage(image, 0, 0, size, size);
        let frame;
        try {
            frame = ctx.getImageData(0, 0, size, size);
        } catch {
            return;
        }

        // Keep the Bayer pattern anchored to the ironwork as the light moves.
        const bayer = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5];
        const colors = [
            [7, 7, 9], [52, 15, 18], [138, 36, 28], [236, 95, 66],
            [255, 160, 120], [255, 208, 164], [255, 242, 207]
        ];
        const maxTone = colors.length - 1;
        const pixels = frame.data;
        const base = new Float32Array(size * size);
        const fuel = new Float32Array(size * size);
        const sparks = [];
        const clamp = n => Math.min(1, Math.max(0, n));

        for (let i = 0; i < base.length; i++) {
            const x = i % size;
            const y = Math.floor(i / size);
            const edge = Math.min(x, y, size - 1 - x, size - 1 - y) / size;
            const bed = clamp((edge - 0.09) * 23);
            const red = pixels[4 * i] / 255;
            const green = pixels[4 * i + 1] / 255;
            const light = (0.46 + 0.24 * bed) * red + (0.49 - 0.17 * bed) * green;
            const threshold = (bayer[(y % 4) * 4 + x % 4] + 0.5) / 16;
            base[i] = (light * 1.1 - 0.057) * maxTone + threshold;
            // Only the redder coals respond to heat. The square rim stays still.
            fuel[i] = bed * clamp((red - green) * 1.4 + 0.04) * 1.1 * maxTone;
            if (bed > 0 && light > 0.72 && Math.random() < 0.018) sparks.push({ x, y });
        }

        // Smoothly interpolate a repeating random field for two scales of draft.
        const field = Float32Array.from({ length: 32 * 32 }, () => Math.random() - 0.5);
        const sample = (x, y) => field[(y & 31) * 32 + (x & 31)];
        const mix = (a, b, k) => a + (b - a) * k;
        const smooth = t => t * t * (3 - 2 * t);
        function noise(x, y) {
            const ix = Math.floor(x);
            const iy = Math.floor(y);
            const u = smooth(x - ix);
            const v = smooth(y - iy);
            return mix(
                mix(sample(ix, iy), sample(ix + 1, iy), u),
                mix(sample(ix, iy + 1), sample(ix + 1, iy + 1), u),
                v
            );
        }

        // One temperature per 4×4 tile, independent of display resolution.
        const tiles = Math.ceil(size / 4);
        const warmth = new Float32Array(tiles * tiles);
        const heat = new Float32Array(tiles * tiles);
        let pointer = null;
        function point(event) {
            const box = canvas.getBoundingClientRect();
            pointer = {
                x: (event.clientX - box.left) / box.width,
                y: (event.clientY - box.top) / box.height
            };
        }
        canvas.addEventListener('pointerdown', point);
        canvas.addEventListener('pointermove', point);
        canvas.addEventListener('pointerleave', () => pointer = null);
        canvas.addEventListener('pointercancel', () => pointer = null);

        function updateHeat(t, elapsed) {
            const cooling = Math.exp(-elapsed * 1.45);
            for (let y = 0; y < tiles; y++) {
                const v = y / tiles;
                const pulse = 0.1 * Math.sin(2 * t + 8 * v);
                for (let x = 0; x < tiles; x++) {
                    const u = x / tiles;
                    const tile = y * tiles + x;
                    const hover = pointer ? 1 - ((u - pointer.x) ** 2 + (v - pointer.y) ** 2) * 22 : 0;
                    warmth[tile] = Math.max(warmth[tile] * cooling, hover);
                    const draft = noise(u * 5 + t * 0.65, v * 5 - t * 0.31);
                    const flicker = noise(u * 14.5 + t * 1.7, v * 17 - t * 1.1);
                    heat[tile] = draft * 0.65 + flicker * 0.21 + pulse + warmth[tile] * 0.37 - 0.035;
                }
            }
        }

        function draw(t, elapsed) {
            updateHeat(t, elapsed);
            for (let y = 0; y < size; y++) {
                const row = Math.floor(y / 4) * tiles;
                for (let x = 0; x < size; x++) {
                    const i = y * size + x;
                    const light = base[i] + fuel[i] * heat[row + Math.floor(x / 4)];
                    const color = colors[Math.min(maxTone, Math.max(0, Math.floor(light)))];
                    pixels[i * 4] = color[0];
                    pixels[i * 4 + 1] = color[1];
                    pixels[i * 4 + 2] = color[2];
                }
            }
            ctx.putImageData(frame, 0, 0);

            ctx.save();
            ctx.globalCompositeOperation = 'lighter';
            sparks.forEach(({ x, y }, i) => {
                const age = (t * (0.36 + 0.16 * Math.cos(i)) + i * 0.618) % 1;
                const drift = age * (Math.sin(i * 91) * 26 - 13) + Math.sin(age * 12 + i) * 1.9;
                const rise = age * (38 + Math.cos(i * 3) * 32);
                ctx.globalAlpha = Math.sin(age * Math.PI) * 0.8;
                ctx.fillStyle = i % 4 ? '#ff7941' : '#ffc598';
                ctx.fillRect(Math.floor(x + drift), Math.floor(y - rise), 1, i % 6 ? 1 : 2);
            });
            ctx.restore();
        }

        const reduced = matchMedia('(prefers-reduced-motion: reduce)');
        let paused = reduced.matches;
        let visible = true;
        let frameId, previous;
        let time = 0;

        function tick(now) {
            if (now - previous >= 50) {
                const elapsed = Math.min((now - previous) / 1000, 0.1);
                time += elapsed;
                draw(time, elapsed);
                previous = now;
            }
            frameId = requestAnimationFrame(tick);
        }

        function sync() {
            cancelAnimationFrame(frameId);
            if (!paused && visible && !document.hidden) {
                previous = performance.now();
                frameId = requestAnimationFrame(tick);
            }
            toggle.classList.toggle('is-paused', paused);
            toggle.title = paused ? toggle.dataset.play : toggle.dataset.pause;
            toggle.setAttribute('aria-label', toggle.title);
        }

        draw(time, 0);
        canvas.hidden = false;
        toggle.hidden = false;
        toggle.addEventListener('click', () => {
            paused = !paused;
            sync();
        });
        reduced.addEventListener('change', () => {
            paused = reduced.matches;
            sync();
        });
        document.addEventListener('visibilitychange', sync);
        if ('IntersectionObserver' in window) {
            new IntersectionObserver(([entry]) => {
                visible = entry.isIntersecting;
                sync();
            }).observe(hearth);
        }
        sync();
    }

    if (image.complete) start();
    else image.addEventListener('load', start, { once: true });
})();
