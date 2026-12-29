/* Readers for .cube LUTs and Lightroom .xmp presets. Each returns plain data or throws an Error whose message is shown to the user. */
(() => {
  const MIX = Engine.MIX, clamp = (v, a, b) => Math.min(b, Math.max(a, v));

  function parseCube(text) {
    let n3 = 0, n1 = 0, min = [0, 0, 0], max = [1, 1, 1]; const v = [];
    for (const raw of text.split(/\r\n|\r|\n/)) {
      const line = raw.trim(); if (!line || line[0] === '#') continue;
      const w = line.split(/\s+/), k = w[0].toUpperCase(), nums = w.slice(1).map(Number);
      if (k === 'TITLE') continue;
      if (k === 'LUT_3D_SIZE') n3 = nums[0]; else if (k === 'LUT_1D_SIZE') n1 = nums[0];
      else if (k === 'DOMAIN_MIN') min = nums.slice(0, 3); else if (k === 'DOMAIN_MAX') max = nums.slice(0, 3);
      else if (k === 'LUT_3D_INPUT_RANGE' || k === 'LUT_1D_INPUT_RANGE') { min = Array(3).fill(nums[0]); max = Array(3).fill(nums[1]); }
      else if (/^[-+.\d]/.test(k)) { const t = w.map(Number); if (t.length < 3 || t.slice(0, 3).some((x) => !Number.isFinite(x))) throw Error('It contains a damaged color row.'); v.push(t[0], t[1], t[2]); }
    }
    if (n1 && n3) throw Error('It combines two tables in one file, which isn’t supported yet.');
    const n = n3 || n1; if (!n) throw Error('It doesn’t look like a .cube LUT.');
    if (!Number.isInteger(n) || n < 2 || (n3 && n > 129)) throw Error('Its table size isn’t supported.');
    if (v.length !== (n3 ? n ** 3 : n) * 3) throw Error('It is incomplete: some color rows are missing.');
    if ([...min, ...max].length !== 6 || min.some((x, i) => !(x < max[i]))) throw Error('Its color range isn’t valid.');
    const N = n3 || 64, data = new Float32Array(N ** 3 * 4);
    if (n3) for (let i = 0, j = 0; i < v.length; i += 3, j += 4) { data[j] = v[i]; data[j + 1] = v[i + 1]; data[j + 2] = v[i + 2]; data[j + 3] = 1; }
    else { // one curve per channel, expanded so the engine has a single path
      const at = (x, c) => { const p = x * (n - 1), a = Math.floor(p), b = Math.min(n - 1, a + 1); return v[a * 3 + c] + (v[b * 3 + c] - v[a * 3 + c]) * (p - a); };
      let j = 0; for (let b = 0; b < N; b++) for (let g = 0; g < N; g++) for (let r = 0; r < N; r++) { data[j++] = at(r / (N - 1), 0); data[j++] = at(g / (N - 1), 1); data[j++] = at(b / (N - 1), 2); data[j++] = 1; }
    }
    return { size: N, data, min, max };
  }

  const CRS = 'http://ns.adobe.com/camera-raw-settings/1.0/', RDF = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#';
  const MAP = {
    Exposure2012: ['exposure', -4, 4], Contrast2012: ['contrast'], Highlights2012: ['highlights'], Shadows2012: ['shadows'], Whites2012: ['whites'], Blacks2012: ['blacks'],
    IncrementalTemperature: ['temp'], IncrementalTint: ['tint'], Vibrance: ['vibrance'], Saturation: ['saturation'], Clarity2012: ['clarity'], Dehaze: ['dehaze'],
    Sharpness: ['sharpen', 0, 100, 1 / 1.5], LuminanceSmoothing: ['noise', 0], PostCropVignetteAmount: ['vignette'], GrainAmount: ['grain', 0],
    SplitToningShadowHue: ['shHue', 0, 360], SplitToningShadowSaturation: ['shAmt', 0], SplitToningHighlightHue: ['hiHue', 0, 360], SplitToningHighlightSaturation: ['hiAmt', 0]
  };
  MIX.forEach((c, i) => { MAP[`HueAdjustment${c}`] = [`m${i}h`]; MAP[`SaturationAdjustment${c}`] = [`m${i}s`]; MAP[`LuminanceAdjustment${c}`] = [`m${i}l`]; });

  function parseXmp(text) {
    const doc = new DOMParser().parseFromString(text, 'application/xml');
    if (doc.getElementsByTagName('parsererror').length) throw Error('The file is damaged or isn’t a Lightroom preset.');
    const s = {}, nodes = {};
    // Top-level descriptions only: nested ones belong to embedded profiles and masks.
    for (const d of [...doc.getElementsByTagNameNS(RDF, 'Description')].filter((x) => x.parentNode.localName === 'RDF')) {
      for (const a of d.attributes) if (a.namespaceURI === CRS) s[a.localName] = a.value;
      for (const c of d.children) if (c.namespaceURI === CRS) { nodes[c.localName] = c; if (!c.children.length) s[c.localName] = c.textContent.trim(); }
    }
    if (!Object.keys(s).length && !Object.keys(nodes).length) throw Error('It has no Lightroom settings in it.');
    const li = (k) => nodes[k] ? [...nodes[k].getElementsByTagNameNS(RDF, 'li')].map((x) => x.textContent.trim()) : [];
    const p = {}; let used = 0;
    for (const k in MAP) {
      const x = parseFloat(s[k]); if (!Number.isFinite(x)) continue; used++;
      const [to, lo = -100, hi = 100, mul = 1] = MAP[k], y = clamp(Math.round(x * mul * 100) / 100, lo, hi);
      if (y !== Engine.DEF[to]) p[to] = y;
    }
    if (/^true$/i.test(s.ConvertToGrayscale || '') || /black/i.test(s.Treatment || '')) {
      p.saturation = -100; used++; MIX.forEach((c, i) => { const x = parseFloat(s[`GrayMixer${c}`]); if (x) p[`m${i}l`] = clamp(x, -100, 100); });
    }
    const points = (k) => li(k).map((t) => t.split(',').map((x) => clamp(parseFloat(x) / 255, 0, 1))).filter((q) => q.length === 2 && q.every(Number.isFinite)).sort((a, b) => a[0] - b[0]).filter((q, i, l) => !i || q[0] - l[i - 1][0] > .004);
    const bent = (c) => c.length > 1 && c.some(([x, y]) => Math.abs(x - y) > .004);
    const c = points('ToneCurvePV2012'), curve = bent(c) ? c : undefined; if (c.length) used++;

    const on = (k) => Math.abs(parseFloat(s[k])) > 0, skipped = [];
    const skip = (test, name) => { if (test) skipped.push(name); };
    skip(s.Temperature !== undefined, 'fixed white balance'); skip(on('Texture'), 'texture');
    skip(['ParametricShadows', 'ParametricDarks', 'ParametricLights', 'ParametricHighlights'].some(on), 'curve region sliders');
    skip(['Red', 'Green', 'Blue'].some((k) => bent(points(`ToneCurvePV2012${k}`))), 'red, green and blue curves');
    skip(on('ColorGradeMidtoneSat') || on('ColorGradeGlobalSat'), 'midtone and global color grading');
    skip(['ColorGradeShadowLum', 'ColorGradeMidtoneLum', 'ColorGradeHighlightLum', 'ColorGradeGlobalLum'].some(on), 'color grading brightness');
    skip(Object.keys(nodes).some((k) => /Corrections$/.test(k) && li(k).length + nodes[k].children.length), 'masks');
    skip(nodes.Look || s.RGBTable, 'the Adobe profile'); skip(s.LensProfileEnable === '1', 'lens correction');
    if (!used) throw Error(s.PresetType === 'Look' || s.RGBTable ? 'It is an Adobe profile, not a preset. Only presets can be imported.' : 'It has no settings Safelight can use. It may be from an older Lightroom version.');
    if (!Object.keys(p).length && !curve) throw Error(skipped.length ? `It only changes things Safelight doesn’t support yet: ${skipped.join(', ')}.` : 'It doesn’t change anything.');
    return { name: li('Name')[0] || (typeof s.Name === 'string' ? s.Name : ''), p, curve, skipped };
  }
  window.Importer = { parseCube, parseXmp };
})();
