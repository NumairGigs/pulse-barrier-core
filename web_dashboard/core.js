(() => {
    "use strict";

    const SOURCE_CLASSES = Object.freeze({
        MATLAB_LIVE: "status-tag tag-good",
        MATLAB_SIM: "status-tag tag-good",
        REPLAY: "status-tag tag-warn",
        SIMULATOR: "status-tag tag-neutral",
        RADAR_OFFLINE: "status-tag tag-bad",
    });

    const STATE_CLASSES = Object.freeze({
        MICRO_CARDIAC_LOCK: "status-tag tag-good",
        MACRO_LIFE_MOVEMENT: "status-tag tag-warn",
        LOW_SQI_SEARCHING: "status-tag tag-warn",
        NO_LIFE: "status-tag tag-neutral",
    });

    const PALETTES = Object.freeze({
        dark: Object.freeze({
            bg: "#0E141B",
            grid: "#22303F",
            axis: "#93A4B8",
            accent: "#38BDF8",
            staticLine: "#76899E",
            peakHold: "#FCD34D",
            cardiac: "#86EFAC",
            barrier: "#FCD34D",
            crosshair: "#E8EEF4",
            lobeFill: "rgba(56, 189, 248, 0.16)",
            reticle: "#86EFAC",
        }),
        light: Object.freeze({
            bg: "#F8FAFC",
            grid: "#CBD5E1",
            axis: "#475569",
            accent: "#0369A1",
            staticLine: "#64748B",
            peakHold: "#B45309",
            cardiac: "#15803D",
            barrier: "#B45309",
            crosshair: "#0F172A",
            lobeFill: "rgba(3, 105, 161, 0.14)",
            reticle: "#15803D",
        }),
    });

    const SCOPE_TITLES = Object.freeze({
        hero: "Spatial Detection Sector / Azimuth AoA",
        range: "Range Profile (Dynamic MTI vs Static)",
        rd: "Range-Doppler Map (Latest 64 Frames)",
        disp: "Chest Phase Displacement (mm)",
        rscg: "Cardiac Proxy (rSCG 0.50-3.50 Hz)",
    });

    const el = {
        badgeSource: document.getElementById("badge-source"),
        badgeState: document.getElementById("badge-state"),
        badgeIntegrity: document.getElementById("badge-integrity"),
        selectMode: document.getElementById("select-mode"),
        selectScenario: document.getElementById("select-scenario"),
        btnPause: document.getElementById("btn-pause"),
        btnPeakHold: document.getElementById("btn-peak-hold"),
        btnClearPeak: document.getElementById("btn-clear-peak"),
        btnRecord: document.getElementById("btn-record"),
        btnTheme: document.getElementById("btn-theme"),
        btnExport: document.getElementById("btn-export"),
        btnViewPolar: document.getElementById("btn-view-polar"),
        btnViewAoa: document.getElementById("btn-view-aoa"),
        btnBannerSim: document.getElementById("btn-banner-sim"),
        btnOfflineSim: document.getElementById("btn-offline-sim"),
        alertBanner: document.getElementById("alert-banner"),
        alertText: document.getElementById("alert-banner-text"),
        heroTitle: document.getElementById("hero-scope-title"),
        offlineOverlay: document.getElementById("offline-overlay"),
        offlineTitle: document.getElementById("offline-title"),
        offlineDetail: document.getElementById("offline-detail"),
        readoutSourceNote: document.getElementById("readout-source-note"),
        valHr: document.getElementById("val-hr"),
        valRr: document.getElementById("val-rr"),
        valSqi: document.getElementById("val-sqi"),
        sqiProgressbar: document.getElementById("sqi-progressbar"),
        sqiFill: document.getElementById("sqi-fill"),
        valVel: document.getElementById("val-vel"),
        valRange: document.getElementById("val-range"),
        valAoa: document.getElementById("val-aoa"),
        valSnr: document.getElementById("val-snr"),
        valBarrier: document.getElementById("val-barrier"),
        valAge: document.getElementById("val-age"),
        valMeta: document.getElementById("val-meta"),
        cursorHero: document.getElementById("cursor-hero"),
        cursorRange: document.getElementById("cursor-range"),
        cursorRd: document.getElementById("cursor-rd"),
        cursorDisp: document.getElementById("cursor-disp"),
        cursorRscg: document.getElementById("cursor-rscg"),
        cursorModal: document.getElementById("cursor-modal"),
        footerRecording: document.getElementById("footer-recording"),
        footerSession: document.getElementById("footer-session"),
        canvasHero: document.getElementById("canvas-hero"),
        canvasRange: document.getElementById("canvas-range"),
        canvasRd: document.getElementById("canvas-rd"),
        canvasDisp: document.getElementById("canvas-disp"),
        canvasRscg: document.getElementById("canvas-rscg"),
        expandModal: document.getElementById("expand-modal"),
        modalTitle: document.getElementById("modal-title"),
        btnModalClose: document.getElementById("btn-modal-close"),
        canvasModal: document.getElementById("canvas-modal"),
    };

    let ws = null;
    let reconnectTimer = null;
    let isPaused = false;
    let isConnected = false;
    let heroMode = "polar";
    let theme = "dark";
    let peakHoldEnabled = false;
    let peakHoldData = null;
    let latestFrame = null;
    let expandedScope = null;
    let lastFocusBeforeModal = null;

    const hover = {
        hero: null,
        range: null,
        rd: null,
        waveT: null,
        modal: null,
    };

    function pal() {
        return theme === "light" ? PALETTES.light : PALETTES.dark;
    }

    function finiteNum(val) {
        if (val === null || val === undefined || val === "" || typeof val === "boolean") {
            return null;
        }
        const n = Number(val);
        return Number.isFinite(n) ? n : null;
    }

    function fmt(val, digits) {
        const n = finiteNum(val);
        return n === null ? "--" : n.toFixed(digits);
    }

    function safeGetTheme() {
        try {
            const saved = window.localStorage.getItem("pb_core_theme");
            return saved === "light" ? "light" : "dark";
        } catch (_err) {
            return "dark";
        }
    }

    function safeSaveTheme(next) {
        try {
            window.localStorage.setItem("pb_core_theme", next);
        } catch (_err) {
            // Storage unavailable in restricted browser contexts.
        }
    }

    function applyTheme(next) {
        theme = next === "light" ? "light" : "dark";
        document.documentElement.setAttribute("data-theme", theme);
        el.btnTheme.setAttribute("aria-pressed", String(theme === "light"));
        el.btnTheme.textContent = theme === "light" ? "Lab Dark" : "Daylight";
        safeSaveTheme(theme);
        redrawAll();
    }

    function setBanner(visible, text, isError, showSimButton) {
        el.alertBanner.hidden = !visible;
        el.alertText.textContent = text;
        el.alertBanner.className = isError ? "alert-strip is-error" : "alert-strip";
        el.btnBannerSim.hidden = !showSimButton;
    }

    function prepCanvas(canvas) {
        if (!canvas) return null;
        const rect = canvas.getBoundingClientRect();
        if (rect.width < 10 || rect.height < 10) return null;
        const w = Math.floor(rect.width);
        const h = Math.floor(rect.height);
        const dpr = Math.min(2, window.devicePixelRatio || 1);
        const targetW = Math.floor(w * dpr);
        const targetH = Math.floor(h * dpr);
        if (canvas.width !== targetW || canvas.height !== targetH) {
            canvas.width = targetW;
            canvas.height = targetH;
        }
        const ctx = canvas.getContext("2d");
        if (!ctx) return null;
        ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
        ctx.fillStyle = pal().bg;
        ctx.fillRect(0, 0, w, h);
        return { ctx, w, h };
    }

    function drawEmptyCanvas(canvas, message) {
        const g = prepCanvas(canvas);
        if (!g) return;
        g.ctx.fillStyle = pal().axis;
        g.ctx.font = '12px ui-monospace, "Cascadia Mono", Consolas, monospace';
        g.ctx.textAlign = "center";
        g.ctx.textBaseline = "middle";
        g.ctx.fillText(message, g.w / 2, g.h / 2);
    }

    function clearScopes(label) {
        drawEmptyCanvas(el.canvasHero, label);
        drawEmptyCanvas(el.canvasRange, label);
        drawEmptyCanvas(el.canvasRd, label);
        drawEmptyCanvas(el.canvasDisp, label);
        drawEmptyCanvas(el.canvasRscg, label);
        if (expandedScope !== null) {
            drawEmptyCanvas(el.canvasModal, label);
        }
    }

    function drawPolarSector(canvas, frame, pointer, readoutEl) {
        const g = prepCanvas(canvas);
        if (!g) return;
        const { ctx, w, h } = g;
        const p = pal();
        const rAxis = Array.isArray(frame.range_axis_m) ? frame.range_axis_m : [];
        const rMax = rAxis.length ? Math.max(3.0, rAxis[rAxis.length - 1]) : 3.0;
        const padT = 30;
        const padB = 34;
        const padX = 50;
        const maxRadW = (w - 2 * padX) / (2 * Math.sin(Math.PI / 3));
        const maxRadH = h - padT - padB;
        const R = Math.max(40, Math.min(maxRadW, maxRadH));
        const cx = w * 0.5;
        const cy = padT + R;

        // 0 deg points straight up (-pi/2 in canvas coordinates).
        const toCanvas = (rM, azDeg) => {
            const rad = ((azDeg - 90) * Math.PI) / 180;
            const px = cx + (rM / rMax) * R * Math.cos(rad);
            const py = cy + (rM / rMax) * R * Math.sin(rad);
            return [px, py];
        };

        const startAng = (-150 * Math.PI) / 180;
        const endAng = (-30 * Math.PI) / 180;

        ctx.strokeStyle = p.grid;
        ctx.lineWidth = 1;
        ctx.font = '11px ui-monospace, "Cascadia Mono", Consolas, monospace';
        ctx.fillStyle = p.axis;
        const ringStep = rMax <= 3.5 ? 0.5 : 1.0;
        for (let r = ringStep; r <= rMax + 1e-4; r += ringStep) {
            const radPx = (r / rMax) * R;
            ctx.beginPath();
            ctx.arc(cx, cy, radPx, startAng, endAng);
            ctx.stroke();
            const [lx, ly] = toCanvas(r, 60);
            ctx.textAlign = "left";
            ctx.textBaseline = "top";
            ctx.fillText(`${r.toFixed(1)}m`, lx + 6, ly + 4);
        }

        [-60, -30, 0, 30, 60].forEach((deg) => {
            const [ex, ey] = toCanvas(rMax, deg);
            ctx.beginPath();
            ctx.moveTo(cx, cy);
            ctx.lineTo(ex, ey);
            ctx.stroke();
            const rad = ((deg - 90) * Math.PI) / 180;
            const labelR = R + (deg === 0 ? 10 : 12);
            const lx = cx + labelR * Math.cos(rad);
            const ly = cy + labelR * Math.sin(rad) - (Math.abs(deg) === 60 ? 8 : 0);
            ctx.textAlign = deg < 0 ? "right" : (deg > 0 ? "left" : "center");
            ctx.textBaseline = deg === 0 ? "bottom" : "middle";
            ctx.fillText(`${deg > 0 ? "+" : ""}${deg}°`, lx, ly);
        });

        ctx.fillStyle = p.accent;
        ctx.fillRect(cx - 8, cy - 2, 16, 4);
        ctx.fillStyle = p.axis;
        ctx.textAlign = "center";
        ctx.textBaseline = "top";
        ctx.fillText("IWR1843 (0 m)", cx, cy + 8);

        const barR = finiteNum(frame.barrier_range_m);
        if (frame.barrier_detected && barR !== null && barR > 0 && barR <= rMax) {
            ctx.save();
            ctx.strokeStyle = p.barrier;
            ctx.lineWidth = 2;
            ctx.setLineDash([6, 5]);
            ctx.beginPath();
            ctx.arc(cx, cy, (barR / rMax) * R, startAng, endAng);
            ctx.stroke();
            ctx.restore();
            const [bx, by] = toCanvas(barR, -60);
            ctx.fillStyle = p.barrier;
            ctx.textAlign = "right";
            ctx.textBaseline = "middle";
            ctx.fillText(`Wall ${barR.toFixed(2)}m`, bx - 6, by);
        }

        const tgtR = finiteNum(frame.target_range_m);
        const tgtAz = finiteNum(frame.target_az_deg);
        const azGrid = Array.isArray(frame.aoa_grid_deg) ? frame.aoa_grid_deg : [];
        const azDb = Array.isArray(frame.aoa_spectrum_db) ? frame.aoa_spectrum_db : [];
        if (frame.detected && tgtR !== null && tgtR > 0 && azGrid.length > 2 && azDb.length === azGrid.length) {
            ctx.save();
            ctx.fillStyle = p.lobeFill;
            ctx.strokeStyle = p.accent;
            ctx.lineWidth = 1.4;
            ctx.beginPath();
            ctx.moveTo(cx, cy);
            for (let i = 0; i < azGrid.length; i++) {
                const norm = Math.max(0, Math.min(1, (azDb[i] + 28) / 28));
                const radial = Math.min(rMax, tgtR * (0.25 + 0.75 * norm));
                const [px, py] = toCanvas(radial, azGrid[i]);
                ctx.lineTo(px, py);
            }
            ctx.closePath();
            ctx.fill();
            ctx.stroke();
            ctx.restore();
        }

        if (frame.detected && tgtR !== null && tgtAz !== null && tgtR <= rMax) {
            const [tx, ty] = toCanvas(tgtR, tgtAz);
            ctx.strokeStyle = p.reticle;
            ctx.lineWidth = 2;
            ctx.beginPath();
            ctx.arc(tx, ty, 9, 0, Math.PI * 2);
            ctx.stroke();
            ctx.beginPath();
            ctx.moveTo(tx - 14, ty);
            ctx.lineTo(tx - 5, ty);
            ctx.moveTo(tx + 5, ty);
            ctx.lineTo(tx + 14, ty);
            ctx.moveTo(tx, ty - 14);
            ctx.lineTo(tx, ty - 5);
            ctx.moveTo(tx, ty + 5);
            ctx.lineTo(tx, ty + 14);
            ctx.stroke();

            ctx.fillStyle = p.reticle;
            ctx.textAlign = tx > cx ? "right" : "left";
            ctx.textBaseline = "bottom";
            ctx.fillText(
                `LOCK ${tgtR.toFixed(2)}m @ ${tgtAz >= 0 ? "+" : ""}${tgtAz.toFixed(1)}°`,
                tx + (tx > cx ? -14 : 14),
                ty - 8
            );
        }

        if (pointer !== null) {
            const dx = pointer.x - cx;
            const dy = cy - pointer.y;
            const rCur = (Math.hypot(dx, dy) / R) * rMax;
            const azCur = (Math.atan2(dx, dy) * 180) / Math.PI;
            if (rCur >= 0 && rCur <= rMax && Math.abs(azCur) <= 60) {
                ctx.save();
                ctx.strokeStyle = p.crosshair;
                ctx.lineWidth = 1;
                ctx.setLineDash([3, 3]);
                ctx.beginPath();
                ctx.arc(cx, cy, (rCur / rMax) * R, startAng, endAng);
                ctx.stroke();
                const [sx, sy] = toCanvas(rMax, azCur);
                ctx.beginPath();
                ctx.moveTo(cx, cy);
                ctx.lineTo(sx, sy);
                ctx.stroke();
                ctx.restore();
                if (readoutEl) {
                    readoutEl.textContent = `Cursor: ${rCur.toFixed(2)} m, ${azCur >= 0 ? "+" : ""}${azCur.toFixed(1)}°`;
                }
                return;
            }
        }
        if (readoutEl) {
            readoutEl.textContent = frame.detected && tgtR !== null && tgtAz !== null
                ? `Target: ${tgtR.toFixed(2)} m @ ${tgtAz >= 0 ? "+" : ""}${tgtAz.toFixed(1)}° | SNR ${fmt(frame.snr_db, 1)} dB`
                : "Hover or tap sector to measure (r, angle)";
        }
    }

    function drawLinePlot(canvas, opts) {
        const { xs, seriesList, yMin, yMax, xUnit, yUnit, markerX, hoverFrac, onCursor } = opts;
        if (!Array.isArray(xs) || xs.length < 2) {
            drawEmptyCanvas(canvas, "No waveform data");
            return;
        }
        const g = prepCanvas(canvas);
        if (!g) return;
        const { ctx, w, h } = g;
        const p = pal();
        const padL = 48;
        const padR = 24;
        const padT = 14;
        const padB = 26;
        const pw = Math.max(20, w - padL - padR);
        const ph = Math.max(20, h - padT - padB);
        const xMin = xs[0];
        const xMax = xs[xs.length - 1] > xMin ? xs[xs.length - 1] : xMin + 1;
        const spanY = yMax > yMin ? yMax - yMin : 1;

        const mapX = (x) => padL + ((x - xMin) / (xMax - xMin)) * pw;
        const mapY = (y) => padT + ph - ((Math.max(yMin, Math.min(yMax, y)) - yMin) / spanY) * ph;

        ctx.strokeStyle = p.grid;
        ctx.lineWidth = 1;
        ctx.font = '11px ui-monospace, "Cascadia Mono", Consolas, monospace';
        ctx.fillStyle = p.axis;

        ctx.textAlign = "right";
        ctx.textBaseline = "middle";
        for (let i = 0; i <= 4; i++) {
            const rawY = yMin + (spanY * i) / 4;
            const yVal = Math.abs(rawY) < 1e-4 ? 0 : rawY;
            const py = mapY(rawY);
            ctx.beginPath();
            ctx.moveTo(padL, py);
            ctx.lineTo(w - padR, py);
            ctx.stroke();
            const lbl = yVal.toFixed(spanY < 6 ? 1 : 0);
            ctx.fillText(lbl === "-0.0" || lbl === "-0" ? lbl.slice(1) : lbl, padL - 6, py);
        }

        ctx.textBaseline = "top";
        for (let i = 0; i <= 4; i++) {
            const xVal = xMin + ((xMax - xMin) * i) / 4;
            const px = mapX(xVal);
            ctx.beginPath();
            ctx.moveTo(px, padT);
            ctx.lineTo(px, h - padB);
            ctx.stroke();
            ctx.textAlign = i === 0 ? "left" : (i === 4 ? "right" : "center");
            ctx.fillText(`${xVal.toFixed(1)}${xUnit}`, px, h - padB + 6);
        }

        ctx.textAlign = "left";
        ctx.textBaseline = "top";
        ctx.fillText(yUnit, padL + 4, 2);

        if (markerX !== null && markerX >= xMin && markerX <= xMax) {
            const mx = mapX(markerX);
            ctx.save();
            ctx.strokeStyle = p.barrier;
            ctx.lineWidth = 1.4;
            ctx.setLineDash([4, 4]);
            ctx.beginPath();
            ctx.moveTo(mx, padT);
            ctx.lineTo(mx, h - padB);
            ctx.stroke();
            ctx.restore();
        }

        seriesList.forEach((s) => {
            if (!Array.isArray(s.ys) || s.ys.length !== xs.length) return;
            ctx.save();
            ctx.strokeStyle = s.color;
            ctx.lineWidth = s.width || 1.8;
            if (s.dashed) ctx.setLineDash([4, 3]);
            ctx.beginPath();
            let started = false;
            for (let i = 0; i < xs.length; i++) {
                const v = finiteNum(s.ys[i]);
                if (v === null) continue;
                const px = mapX(xs[i]);
                const py = mapY(v);
                if (!started) {
                    ctx.moveTo(px, py);
                    started = true;
                } else {
                    ctx.lineTo(px, py);
                }
            }
            ctx.stroke();
            ctx.restore();
        });

        if (hoverFrac !== null && hoverFrac >= 0 && hoverFrac <= 1) {
            const idx = Math.max(0, Math.min(xs.length - 1, Math.round(hoverFrac * (xs.length - 1))));
            const cx = mapX(xs[idx]);
            ctx.save();
            ctx.strokeStyle = p.crosshair;
            ctx.lineWidth = 1;
            ctx.setLineDash([3, 3]);
            ctx.beginPath();
            ctx.moveTo(cx, padT);
            ctx.lineTo(cx, h - padB);
            ctx.stroke();
            ctx.restore();

            seriesList.forEach((s) => {
                if (!Array.isArray(s.ys) || s.ys.length !== xs.length) return;
                const v = finiteNum(s.ys[idx]);
                if (v === null) return;
                ctx.fillStyle = s.color;
                ctx.beginPath();
                ctx.arc(cx, mapY(v), 3.5, 0, Math.PI * 2);
                ctx.fill();
            });
            if (onCursor) onCursor(idx, xs[idx]);
        } else if (onCursor) {
            onCursor(null, null);
        }
    }

    function autoBounds(arr, padFrac, minSpan) {
        let lo = Infinity;
        let hi = -Infinity;
        for (let i = 0; i < arr.length; i++) {
            const v = finiteNum(arr[i]);
            if (v === null) continue;
            if (v < lo) lo = v;
            if (v > hi) hi = v;
        }
        if (!Number.isFinite(lo) || !Number.isFinite(hi)) return [-1, 1];
        const span = Math.max(minSpan, hi - lo);
        const mid = 0.5 * (lo + hi);
        const half = 0.5 * span * (1 + padFrac);
        return [mid - half, mid + half];
    }

    function heatColor(t) {
        const clamped = Math.max(0, Math.min(1, t));
        if (theme === "light") {
            const r = Math.round(236 - 200 * Math.pow(clamped, 1.3) + 190 * Math.pow(clamped, 3.0));
            const g = Math.round(244 - 165 * Math.pow(clamped, 1.2) + 60 * Math.pow(clamped, 3.0));
            const b = Math.round(252 - 90 * clamped - 130 * Math.pow(clamped, 2.2));
            return `rgb(${Math.max(10, Math.min(255, r))},${Math.max(15, Math.min(255, g))},${Math.max(15, Math.min(255, b))})`;
        }
        const r = Math.round(14 + 240 * Math.pow(clamped, 2.0));
        const g = Math.round(22 + 188 * Math.pow(clamped, 1.15));
        const b = Math.round(36 + 210 * (clamped < 0.65 ? clamped / 0.65 : 1 - (clamped - 0.65) * 1.6));
        return `rgb(${r},${g},${Math.max(18, b)})`;
    }

    function drawHeatmap(canvas, frame, pointer, readoutEl) {
        const rd = frame.range_doppler_db;
        const rAxis = frame.range_axis_m;
        const dopplerMaxMms = frame.doppler_max_mms;
        if (!Array.isArray(rd) || rd.length < 2 || !Array.isArray(rd[0]) || rd[0].length < 2) {
            drawEmptyCanvas(canvas, "No Range-Doppler data");
            return;
        }
        const g = prepCanvas(canvas);
        if (!g) return;
        const { ctx, w, h } = g;
        const p = pal();
        const padL = 48;
        const padR = 64;
        const padT = 12;
        const padB = 26;
        const pw = Math.max(20, w - padL - padR);
        const ph = Math.max(20, h - padT - padB);
        const rows = rd.length;
        const cols = rd[0].length;

        let zMin = Infinity;
        let zMax = -Infinity;
        for (let r = 0; r < rows; r++) {
            for (let c = 0; c < cols; c++) {
                const v = finiteNum(rd[r][c]);
                if (v === null) continue;
                if (v < zMin) zMin = v;
                if (v > zMax) zMax = v;
            }
        }
        const span = Math.max(10, zMax - zMin);
        const cellW = pw / cols;
        const cellH = ph / rows;

        for (let r = 0; r < rows; r++) {
            for (let c = 0; c < cols; c++) {
                const v = finiteNum(rd[r][c]);
                const t = v === null ? 0 : (v - zMin) / span;
                ctx.fillStyle = heatColor(t);
                ctx.fillRect(padL + c * cellW, padT + (rows - 1 - r) * cellH, Math.ceil(cellW), Math.ceil(cellH));
            }
        }

        ctx.strokeStyle = p.grid;
        ctx.strokeRect(padL, padT, pw, ph);

        const barX = padL + pw + 10;
        const barW = 10;
        for (let y = 0; y < ph; y++) {
            const t = 1 - y / Math.max(1, ph - 1);
            ctx.fillStyle = heatColor(t);
            ctx.fillRect(barX, padT + y, barW, 1);
        }
        ctx.strokeStyle = p.grid;
        ctx.strokeRect(barX, padT, barW, ph);
        ctx.fillStyle = p.axis;
        ctx.font = '10px ui-monospace, "Cascadia Mono", Consolas, monospace';
        ctx.textAlign = "left";
        ctx.textBaseline = "top";
        ctx.fillText(`${zMax.toFixed(0)} dB`, barX + barW + 4, padT);
        ctx.textBaseline = "bottom";
        ctx.fillText(`${zMin.toFixed(0)}`, barX + barW + 4, padT + ph);

        ctx.font = '11px ui-monospace, "Cascadia Mono", Consolas, monospace';
        const r0 = Array.isArray(rAxis) && rAxis.length ? rAxis[0] : 0.1;
        const r1 = Array.isArray(rAxis) && rAxis.length ? rAxis[rAxis.length - 1] : 3.0;
        ctx.textBaseline = "top";
        ctx.textAlign = "left";
        ctx.fillText(`${r0.toFixed(1)}m`, padL, h - padB + 6);
        ctx.textAlign = "center";
        ctx.fillText(`${((r0 + r1) * 0.5).toFixed(1)}m`, padL + pw * 0.5, h - padB + 6);
        ctx.textAlign = "right";
        ctx.fillText(`${r1.toFixed(1)}m`, padL + pw, h - padB + 6);

        ctx.textAlign = "right";
        ctx.textBaseline = "middle";
        const dm = finiteNum(dopplerMaxMms) || 48;
        ctx.fillText(`+${dm.toFixed(0)}`, padL - 6, padT + 4);
        ctx.fillText("0", padL - 6, padT + ph * 0.5);
        ctx.fillText(`-${dm.toFixed(0)}`, padL - 6, padT + ph - 4);

        if (pointer !== null && pointer.x >= padL && pointer.x <= padL + pw && pointer.y >= padT && pointer.y <= padT + ph) {
            const c = Math.max(0, Math.min(cols - 1, Math.floor(((pointer.x - padL) / pw) * cols)));
            const rInv = Math.max(0, Math.min(rows - 1, Math.floor(((pointer.y - padT) / ph) * rows)));
            const rIdx = rows - 1 - rInv;
            const rVal = r0 + (c / Math.max(1, cols - 1)) * (r1 - r0);
            const vVal = ((rIdx / Math.max(1, rows - 1)) * 2 - 1) * dm;
            const pVal = finiteNum(rd[rIdx][c]);

            ctx.save();
            ctx.strokeStyle = p.crosshair;
            ctx.lineWidth = 1;
            ctx.setLineDash([3, 3]);
            ctx.beginPath();
            ctx.moveTo(pointer.x, padT);
            ctx.lineTo(pointer.x, padT + ph);
            ctx.moveTo(padL, pointer.y);
            ctx.lineTo(padL + pw, pointer.y);
            ctx.stroke();
            ctx.restore();

            if (readoutEl) {
                readoutEl.textContent = `Cursor: ${rVal.toFixed(2)} m, ${vVal >= 0 ? "+" : ""}${vVal.toFixed(1)} mm/s, ${pVal === null ? "--" : pVal.toFixed(1)} dB`;
            }
            return;
        }
        if (readoutEl) {
            readoutEl.textContent = `Doppler span: +/- ${dm.toFixed(1)} mm/s | Peak ${zMax.toFixed(1)} dB`;
        }
    }

    function updatePeakHold(dynArr) {
        if (!peakHoldEnabled || !Array.isArray(dynArr) || dynArr.length === 0) return;
        if (!Array.isArray(peakHoldData) || peakHoldData.length !== dynArr.length) {
            peakHoldData = dynArr.slice();
            return;
        }
        for (let i = 0; i < dynArr.length; i++) {
            const v = finiteNum(dynArr[i]);
            const cur = finiteNum(peakHoldData[i]);
            if (v !== null && (cur === null || v > cur)) {
                peakHoldData[i] = v;
            }
        }
    }

    function drawScopeByKey(key, canvas, frame, pointer, readoutEl) {
        const p = pal();
        if (key === "hero") {
            if (heroMode === "polar") {
                drawPolarSector(canvas, frame, pointer, readoutEl);
            } else {
                const frac = pointer ? (pointer.x - 48) / Math.max(20, canvas.getBoundingClientRect().width - 72) : null;
                drawLinePlot(canvas, {
                    xs: frame.aoa_grid_deg,
                    seriesList: [{ ys: frame.aoa_spectrum_db, color: p.accent, width: 2.0 }],
                    yMin: -30,
                    yMax: 2,
                    xUnit: "°",
                    yUnit: "dB",
                    markerX: finiteNum(frame.target_az_deg),
                    hoverFrac: frac,
                    onCursor: (idx, degVal) => {
                        if (!readoutEl) return;
                        if (idx === null) {
                            readoutEl.textContent = `Peak AoA: ${fmt(frame.target_az_deg, 1)}° | -60° to +60°`;
                        } else {
                            readoutEl.textContent = `Cursor: ${degVal >= 0 ? "+" : ""}${degVal.toFixed(1)}°, ${fmt(frame.aoa_spectrum_db[idx], 1)} dB`;
                        }
                    },
                });
            }
        } else if (key === "range") {
            const series = [
                { ys: frame.range_static_db, color: p.staticLine, width: 1.3 },
                { ys: frame.range_dyn_db, color: p.accent, width: 2.0 },
            ];
            const combined = (Array.isArray(frame.range_dyn_db) ? frame.range_dyn_db : []).concat(
                Array.isArray(frame.range_static_db) ? frame.range_static_db : []
            );
            if (peakHoldEnabled && Array.isArray(peakHoldData) && peakHoldData.length === (frame.range_axis_m || []).length) {
                series.push({ ys: peakHoldData, color: p.peakHold, width: 1.4, dashed: true });
                for (let i = 0; i < peakHoldData.length; i++) combined.push(peakHoldData[i]);
            }
            const [rLo, rHi] = autoBounds(combined, 0.12, 30);
            const frac = pointer ? (pointer.x - 48) / Math.max(20, canvas.getBoundingClientRect().width - 72) : null;
            drawLinePlot(canvas, {
                xs: frame.range_axis_m,
                seriesList: series,
                yMin: rLo,
                yMax: rHi,
                xUnit: "m",
                yUnit: "dB",
                markerX: frame.barrier_detected ? finiteNum(frame.barrier_range_m) : null,
                hoverFrac: frac,
                onCursor: (idx, rVal) => {
                    if (!readoutEl) return;
                    if (idx === null) {
                        readoutEl.textContent = peakHoldEnabled
                            ? "Cyan: MTI | Slate: Static | Amber dashed: Peak Hold"
                            : "Cyan: MTI | Slate: Static | Amber vertical: Barrier";
                    } else {
                        const pkTxt = peakHoldEnabled && peakHoldData ? ` | Peak ${fmt(peakHoldData[idx], 1)}` : "";
                        readoutEl.textContent = `Cursor: ${rVal.toFixed(2)} m | Dyn ${fmt(frame.range_dyn_db[idx], 1)} dB | Stat ${fmt(frame.range_static_db[idx], 1)} dB${pkTxt}`;
                    }
                },
            });
        } else if (key === "rd") {
            drawHeatmap(canvas, frame, pointer, readoutEl);
        } else if (key === "disp") {
            const [dLo, dHi] = autoBounds(frame.phase_disp_mm || [], 0.25, 0.5);
            const frac = key === expandedScope && pointer
                ? (pointer.x - 48) / Math.max(20, canvas.getBoundingClientRect().width - 72)
                : hover.waveT;
            drawLinePlot(canvas, {
                xs: frame.time_axis_s,
                seriesList: [{ ys: frame.phase_disp_mm, color: p.accent, width: 1.9 }],
                yMin: dLo,
                yMax: dHi,
                xUnit: "s",
                yUnit: "mm",
                markerX: null,
                hoverFrac: frac,
                onCursor: (idx, tVal) => {
                    if (!readoutEl) return;
                    if (idx === null) {
                        readoutEl.textContent = "Hover either waveform to lock synchronized time cursor";
                    } else {
                        readoutEl.textContent = `t = ${tVal.toFixed(2)} s | Displacement = ${fmt(frame.phase_disp_mm[idx], 3)} mm`;
                    }
                },
            });
        } else if (key === "rscg") {
            const [rLo, rHi] = autoBounds(frame.rscg_wave || [], 0.25, 0.4);
            const frac = key === expandedScope && pointer
                ? (pointer.x - 48) / Math.max(20, canvas.getBoundingClientRect().width - 72)
                : hover.waveT;
            drawLinePlot(canvas, {
                xs: frame.time_axis_s,
                seriesList: [{ ys: frame.rscg_wave, color: p.cardiac, width: 1.8 }],
                yMin: rLo,
                yMax: rHi,
                xUnit: "s",
                yUnit: "mm/s",
                markerX: null,
                hoverFrac: frac,
                onCursor: (idx, tVal) => {
                    if (!readoutEl) return;
                    if (idx === null) {
                        readoutEl.textContent = "Bandpass filtered micro-velocity (0.50-3.50 Hz)";
                    } else {
                        readoutEl.textContent = `t = ${tVal.toFixed(2)} s | rSCG = ${fmt(frame.rscg_wave[idx], 3)} mm/s`;
                    }
                },
            });
        }
    }

    function updateSqiBar(sqiVal) {
        const n = finiteNum(sqiVal);
        const pct = n === null ? 0 : Math.max(0, Math.min(100, n));
        el.valSqi.textContent = n === null ? "--%" : `${pct.toFixed(0)}%`;
        el.sqiProgressbar.setAttribute("aria-valuenow", String(Math.round(pct)));
        el.sqiFill.style.width = `${pct}%`;
        if (pct >= 65) {
            el.sqiFill.className = "sqi-fill is-good";
        } else if (pct >= 45) {
            el.sqiFill.className = "sqi-fill is-warn";
        } else {
            el.sqiFill.className = "sqi-fill";
        }
    }

    function renderFrame(frame) {
        if (!frame || typeof frame !== "object") return;
        const src = String(frame.source || "RADAR_OFFLINE");
        const isOffline = Boolean(frame.offline) || Boolean(frame.stale) || src === "RADAR_OFFLINE";
        const st = isOffline ? "NO_LIFE" : String(frame.state || "NO_LIFE");
        const integrity = isOffline ? "OFFLINE" : String(frame.capture_integrity || "ok").toUpperCase();

        el.badgeSource.textContent = src.replace(/_/g, " ");
        el.badgeSource.className = Object.hasOwn(SOURCE_CLASSES, src) ? SOURCE_CLASSES[src] : "status-tag tag-bad";

        el.badgeState.textContent = st.replace(/_/g, " ");
        el.badgeState.className = Object.hasOwn(STATE_CLASSES, st) ? STATE_CLASSES[st] : "status-tag tag-neutral";

        el.badgeIntegrity.textContent = integrity;
        el.badgeIntegrity.className = integrity === "OK"
            ? "status-tag tag-good"
            : (integrity === "PACKET_LOSS" ? "status-tag tag-warn" : "status-tag tag-bad");

        el.readoutSourceNote.textContent = `Source: ${src.replace(/_/g, " ")}`;

        if (isOffline) {
            const reason = frame.offline_reason ? String(frame.offline_reason).replace(/_/g, " ") : "no live stream";
            setBanner(true, `RADAR OFFLINE (${reason}). Stale vitals are suppressed until frames resume.`, true, true);
            el.offlineOverlay.hidden = false;
            el.offlineTitle.textContent = "RADAR OFFLINE";
            el.offlineDetail.textContent = `Reason: ${reason}. Live vitals stay cleared until new packets arrive on /api/frame.`;
            el.valHr.textContent = "--";
            el.valRr.textContent = "--";
            updateSqiBar(null);
            el.valVel.textContent = "Motion v_rms: -- mm/s";
            el.valRange.textContent = "-- m";
            el.valAoa.textContent = "-- deg";
            el.valSnr.textContent = "-- dB";
            el.valBarrier.textContent = "--";
            el.valAge.textContent = frame.stream_age_s !== null && frame.stream_age_s !== undefined ? `${fmt(frame.stream_age_s, 1)} s` : "-- s";
            el.valMeta.textContent = `-- | ${String(frame.lvds_layout || "--")}`;
            clearScopes("RADAR OFFLINE");
        } else {
            el.offlineOverlay.hidden = true;
            if (!isPaused) setBanner(false, "", false, false);
            updatePeakHold(frame.range_dyn_db);

            el.valHr.textContent = fmt(frame.hr_bpm, 1);
            el.valRr.textContent = fmt(frame.rr_bpm, 1);
            updateSqiBar(frame.sqi_pct);
            el.valVel.textContent = `Motion v_rms: ${fmt(frame.vel_rms_mms, 2)} mm/s`;
            el.valRange.textContent = `${fmt(frame.target_range_m, 2)} m`;
            el.valAoa.textContent = `${fmt(frame.target_az_deg, 1)} deg`;
            el.valSnr.textContent = `${fmt(frame.snr_db, 1)} dB`;
            el.valBarrier.textContent = frame.barrier_detected
                ? `${fmt(frame.barrier_range_m, 2)} m (${fmt(frame.barrier_snr_db, 1)} dB${frame.brcmi_active ? ", CMI" : ""})`
                : "None detected";
            el.valAge.textContent = `${fmt(frame.stream_age_s, 2)} s`;
            el.valMeta.textContent = `F${frame.frame_id} | ${String(frame.lvds_layout || "--")}`;

            drawScopeByKey("hero", el.canvasHero, frame, hover.hero, el.cursorHero);
            drawScopeByKey("range", el.canvasRange, frame, hover.range, el.cursorRange);
            drawScopeByKey("rd", el.canvasRd, frame, hover.rd, el.cursorRd);
            drawScopeByKey("disp", el.canvasDisp, frame, null, el.cursorDisp);
            drawScopeByKey("rscg", el.canvasRscg, frame, null, el.cursorRscg);

            if (expandedScope !== null) {
                drawScopeByKey(expandedScope, el.canvasModal, frame, hover.modal, el.cursorModal);
            }
        }

        const recActive = Boolean(frame.recording_active);
        el.btnRecord.setAttribute("aria-pressed", String(recActive));
        el.btnRecord.textContent = recActive ? "Stop Recording" : "Record CSV";
        el.footerRecording.textContent = recActive
            ? `Recording captures/${String(frame.recording_file || "session.csv")} (${frame.recording_rows || 0} rows)`
            : "CSV captures save under captures/";
        el.footerSession.textContent = `Session: ${String(frame.session_id || "--")} | Profile: ${String(frame.profile || "--")}`;

        if (frame.server_mode && el.selectMode.value !== frame.server_mode) {
            el.selectMode.value = frame.server_mode;
        }
    }

    function renderDisconnected() {
        isConnected = false;
        el.badgeSource.textContent = "DISCONNECTED";
        el.badgeSource.className = "status-tag tag-bad";
        el.badgeState.textContent = "NO LINK";
        el.badgeState.className = "status-tag tag-bad";
        el.badgeIntegrity.textContent = "OFFLINE";
        el.badgeIntegrity.className = "status-tag tag-bad";
        setBanner(true, "Disconnected from core_server.py. Reconnecting automatically in 2 s...", true, false);
        el.offlineOverlay.hidden = false;
        el.offlineTitle.textContent = "Telemetry Bridge Disconnected";
        el.offlineDetail.textContent = "WebSocket connection closed. Confirm server/core_server.py is running on port 8000.";
        el.valHr.textContent = "--";
        el.valRr.textContent = "--";
        updateSqiBar(null);
        el.valRange.textContent = "-- m";
        el.valAoa.textContent = "-- deg";
        el.valSnr.textContent = "-- dB";
        el.valBarrier.textContent = "--";
        el.valAge.textContent = "-- s";
        clearScopes("DISCONNECTED");
    }

    function redrawAll() {
        if (!isConnected) {
            renderDisconnected();
        } else if (latestFrame !== null) {
            renderFrame(latestFrame);
        } else {
            clearScopes("Connecting...");
        }
    }

    function scheduleReconnect() {
        if (reconnectTimer !== null) return;
        reconnectTimer = window.setTimeout(() => {
            reconnectTimer = null;
            connect();
        }, 2000);
    }

    function connect() {
        if (reconnectTimer !== null) {
            window.clearTimeout(reconnectTimer);
            reconnectTimer = null;
        }
        const proto = window.location.protocol === "https:" ? "wss:" : "ws:";
        const socket = new WebSocket(`${proto}//${window.location.host}/ws`);
        ws = socket;

        socket.onopen = () => {
            if (ws !== socket) return;
            isConnected = true;
            if (!isPaused) setBanner(false, "", false, false);
        };

        socket.onmessage = (evt) => {
            if (ws !== socket || isPaused) return;
            try {
                const frame = JSON.parse(evt.data);
                latestFrame = frame;
                renderFrame(frame);
            } catch (_err) {
                setBanner(true, "Received malformed JSON frame from server.", true, false);
            }
        };

        socket.onclose = () => {
            if (ws !== socket) return;
            ws = null;
            renderDisconnected();
            scheduleReconnect();
        };

        socket.onerror = () => {
            if (socket.readyState === WebSocket.OPEN || socket.readyState === WebSocket.CONNECTING) {
                socket.close();
            }
        };
    }

    async function postJson(url, body) {
        const res = await fetch(url, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: body ? JSON.stringify(body) : "{}",
        });
        if (!res.ok) {
            throw new Error(`HTTP ${res.status}`);
        }
        return res.json();
    }

    function switchToSimulator() {
        postJson("/api/mode", { mode: "SIMULATOR" })
            .then(() => {
                el.selectMode.value = "SIMULATOR";
            })
            .catch((err) => {
                setBanner(true, `Failed to switch mode: ${err.message}`, true, false);
            });
    }

    function togglePause() {
        isPaused = !isPaused;
        el.btnPause.setAttribute("aria-pressed", String(isPaused));
        el.btnPause.textContent = isPaused ? "Resume" : "Pause";
        if (isPaused) {
            setBanner(true, "Display paused for inspection. Hover any scope to measure; press Space or Resume to continue.", false, false);
        } else if (!isConnected) {
            renderDisconnected();
        } else {
            setBanner(false, "", false, false);
            if (latestFrame !== null) renderFrame(latestFrame);
        }
    }

    function togglePeakHold() {
        peakHoldEnabled = !peakHoldEnabled;
        if (!peakHoldEnabled) {
            peakHoldData = null;
        } else if (latestFrame && Array.isArray(latestFrame.range_dyn_db)) {
            peakHoldData = latestFrame.range_dyn_db.slice();
        }
        el.btnPeakHold.setAttribute("aria-pressed", String(peakHoldEnabled));
        el.btnClearPeak.hidden = !peakHoldEnabled;
        redrawAll();
    }

    function toggleRecord() {
        const active = el.btnRecord.getAttribute("aria-pressed") === "true";
        const url = active ? "/api/record/stop" : "/api/record/start";
        postJson(url, null)
            .then((resp) => {
                el.footerRecording.textContent = resp.recording_active
                    ? `Recording captures/${resp.file}`
                    : `Saved captures/${resp.file || "session.csv"} (${resp.rows || 0} rows)`;
            })
            .catch((err) => {
                setBanner(true, `Recording control failed: ${err.message}`, true, false);
            });
    }

    function openExpandModal(scopeKey) {
        if (!Object.hasOwn(SCOPE_TITLES, scopeKey)) return;
        lastFocusBeforeModal = document.activeElement;
        expandedScope = scopeKey;
        hover.modal = null;
        el.modalTitle.textContent = SCOPE_TITLES[scopeKey];
        el.expandModal.hidden = false;
        el.btnModalClose.focus();
        redrawAll();
    }

    function closeExpandModal() {
        if (expandedScope === null) return;
        expandedScope = null;
        hover.modal = null;
        el.expandModal.hidden = true;
        if (lastFocusBeforeModal && typeof lastFocusBeforeModal.focus === "function") {
            lastFocusBeforeModal.focus();
        }
    }

    function bindCanvasPointer(canvas, onMove, onLeave) {
        const readPoint = (evt) => {
            const rect = canvas.getBoundingClientRect();
            return { x: evt.clientX - rect.left, y: evt.clientY - rect.top, width: rect.width };
        };
        canvas.addEventListener("pointermove", (evt) => {
            onMove(readPoint(evt));
            if (latestFrame !== null && isConnected) renderFrame(latestFrame);
        });
        canvas.addEventListener("pointerdown", (evt) => {
            onMove(readPoint(evt));
            if (latestFrame !== null && isConnected) renderFrame(latestFrame);
        });
        canvas.addEventListener("pointerleave", () => {
            onLeave();
            if (latestFrame !== null && isConnected) renderFrame(latestFrame);
        });
    }

    bindCanvasPointer(el.canvasHero, (pt) => { hover.hero = pt; }, () => { hover.hero = null; });
    bindCanvasPointer(el.canvasRange, (pt) => { hover.range = pt; }, () => { hover.range = null; });
    bindCanvasPointer(el.canvasRd, (pt) => { hover.rd = pt; }, () => { hover.rd = null; });
    bindCanvasPointer(
        el.canvasDisp,
        (pt) => { hover.waveT = Math.max(0, Math.min(1, (pt.x - 48) / Math.max(20, pt.width - 72))); },
        () => { hover.waveT = null; }
    );
    bindCanvasPointer(
        el.canvasRscg,
        (pt) => { hover.waveT = Math.max(0, Math.min(1, (pt.x - 48) / Math.max(20, pt.width - 72))); },
        () => { hover.waveT = null; }
    );
    bindCanvasPointer(el.canvasModal, (pt) => { hover.modal = pt; }, () => { hover.modal = null; });

    el.btnViewPolar.addEventListener("click", () => {
        heroMode = "polar";
        el.btnViewPolar.setAttribute("aria-pressed", "true");
        el.btnViewAoa.setAttribute("aria-pressed", "false");
        el.heroTitle.textContent = "Spatial Detection Sector (0-3.0 m, +/-60 deg)";
        redrawAll();
    });

    el.btnViewAoa.addEventListener("click", () => {
        heroMode = "aoa";
        el.btnViewPolar.setAttribute("aria-pressed", "false");
        el.btnViewAoa.setAttribute("aria-pressed", "true");
        el.heroTitle.textContent = "Azimuth AoA Spectrum (Capon MVDR)";
        redrawAll();
    });

    el.btnPause.addEventListener("click", togglePause);
    el.btnPeakHold.addEventListener("click", togglePeakHold);
    el.btnClearPeak.addEventListener("click", () => {
        peakHoldData = latestFrame && Array.isArray(latestFrame.range_dyn_db) ? latestFrame.range_dyn_db.slice() : null;
        redrawAll();
    });
    el.btnRecord.addEventListener("click", toggleRecord);
    el.btnTheme.addEventListener("click", () => applyTheme(theme === "dark" ? "light" : "dark"));
    el.btnBannerSim.addEventListener("click", switchToSimulator);
    el.btnOfflineSim.addEventListener("click", switchToSimulator);

    el.selectMode.addEventListener("change", () => {
        postJson("/api/mode", { mode: el.selectMode.value }).catch((err) => {
            setBanner(true, `Failed to change mode: ${err.message}`, true, false);
        });
    });

    el.selectScenario.addEventListener("change", () => {
        postJson("/api/scenario", { scenario: el.selectScenario.value }).catch((err) => {
            setBanner(true, `Failed to change scenario: ${err.message}`, true, false);
        });
    });

    el.btnExport.addEventListener("click", () => {
        if (latestFrame === null) {
            setBanner(true, "No frame available to export yet.", true, false);
            return;
        }
        const blob = new Blob([JSON.stringify(latestFrame, null, 2)], { type: "application/json" });
        const url = URL.createObjectURL(blob);
        const a = document.createElement("a");
        a.href = url;
        a.download = `pulse_barrier_frame_${latestFrame.frame_id || 0}.json`;
        document.body.appendChild(a);
        a.click();
        document.body.removeChild(a);
        window.setTimeout(() => URL.revokeObjectURL(url), 1000);
    });

    document.querySelectorAll("[data-expand]").forEach((btn) => {
        btn.addEventListener("click", () => {
            openExpandModal(btn.getAttribute("data-expand"));
        });
    });

    el.btnModalClose.addEventListener("click", closeExpandModal);
    el.expandModal.addEventListener("click", (evt) => {
        if (evt.target === el.expandModal) closeExpandModal();
    });

    document.addEventListener("keydown", (evt) => {
        if (evt.key === "Escape" && expandedScope !== null) {
            evt.preventDefault();
            closeExpandModal();
            return;
        }
        const tag = evt.target && evt.target.tagName ? evt.target.tagName.toUpperCase() : "";
        if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || tag === "BUTTON") return;
        if (evt.code === "Space") {
            evt.preventDefault();
            togglePause();
        } else if (evt.key === "h" || evt.key === "H") {
            evt.preventDefault();
            togglePeakHold();
        } else if (evt.key === "r" || evt.key === "R") {
            evt.preventDefault();
            toggleRecord();
        } else if (evt.key === "l" || evt.key === "L") {
            evt.preventDefault();
            applyTheme(theme === "dark" ? "light" : "dark");
        }
    });

    window.addEventListener("resize", redrawAll);

    applyTheme(safeGetTheme());
    clearScopes("Connecting...");
    connect();
})();
