/* Image engine: every adjustment is a parameter, the source pixels are never modified. */
(() => {
  const MIX = ['Red', 'Orange', 'Yellow', 'Green', 'Aqua', 'Blue', 'Purple', 'Magenta'];
  const DEF = {
    exposure: 0, contrast: 0, highlights: 0, shadows: 0, whites: 0, blacks: 0,
    temp: 0, tint: 0, vibrance: 0, saturation: 0,
    clarity: 0, dehaze: 0, sharpen: 0, noise: 0, vignette: 0, grain: 0,
    shHue: 220, shAmt: 0, hiHue: 45, hiAmt: 0
  };
  MIX.forEach((_, i) => { DEF[`m${i}h`] = 0; DEF[`m${i}s`] = 0; DEF[`m${i}l`] = 0; });
  const newEdit = () => ({
    p: { ...DEF }, curve: [[0, 0], [1, 1]], crop: { x: 0, y: 0, w: 1, h: 1 },
    angle: 0, rot: 0, flip: false, preset: null, strength: 100, look: null
  });
  const clone = (e) => JSON.parse(JSON.stringify(e));
  const pristine = (() => { const e = newEdit(); delete e.preset; delete e.strength; return JSON.stringify(e); })();
  const isPristine = (e) => { const c = clone(e); delete c.preset; delete c.strength; return JSON.stringify(c) === pristine; };

  /* ---- source loading ---- */
  const waiting = {}, sources = {};
  window.__photo = (id, uri) => {
    const img = new Image();
    img.onload = () => waiting[id].ok(img);
    img.onerror = () => waiting[id].fail(new Error('decode'));
    img.src = uri;
  };
  function load(id) {
    if (sources[id]) return sources[id];
    return sources[id] = new Promise((ok, fail) => {
      waiting[id] = { ok, fail };
      const s = document.createElement('script');
      s.src = `assets/data/${id}.js`;
      s.onerror = () => { delete sources[id]; fail(new Error('load')); };
      document.head.append(s);
    });
  }

  /* ---- geometry: output position -> source position ---- */
  function geometry(photo, e, full) {
    const odd = e.rot % 2 !== 0;
    const bw = odd ? photo.h : photo.w, bh = odd ? photo.w : photo.h;
    const c = full ? { x: 0, y: 0, w: 1, h: 1 } : e.crop;
    const a = e.angle * Math.PI / 180, co = Math.cos(a), si = Math.sin(a);
    const z = Math.abs(co) + Math.abs(si) * Math.max(bw / bh, bh / bw);
    const f = (vx, vy) => {
      const x0 = (c.x + vx * c.w - .5) * bw, y0 = (c.y + vy * c.h - .5) * bh;
      let x = (x0 * co + y0 * si) / z, y = (-x0 * si + y0 * co) / z;
      if (e.flip) x = -x;
      for (let i = 0; i < e.rot; i++) [x, y] = [y, -x];
      return [x / photo.w + .5, y / photo.h + .5];
    };
    const o = f(0, 0), i = f(1, 0), j = f(0, 1);
    return {
      base: bw / bh, ratio: (c.w * bw) / (c.h * bh), width: c.w * bw, height: c.h * bh,
      m: [i[0] - o[0], i[1] - o[1], 0, j[0] - o[0], j[1] - o[1], 0, o[0], o[1], 1]
    };
  }

  /* ---- tone curve, monotone cubic ---- */
  function curveFn(pts) {
    const n = pts.length, d = [], m = [];
    for (let i = 0; i < n - 1; i++) d[i] = (pts[i + 1][1] - pts[i][1]) / Math.max(1e-4, pts[i + 1][0] - pts[i][0]);
    m[0] = d[0]; m[n - 1] = d[n - 2];
    for (let i = 1; i < n - 1; i++) m[i] = d[i - 1] * d[i] <= 0 ? 0 : 2 * d[i - 1] * d[i] / (d[i - 1] + d[i]);
    return (x) => {
      if (x <= pts[0][0]) return pts[0][1];
      if (x >= pts[n - 1][0]) return pts[n - 1][1];
      let i = 0; while (x > pts[i + 1][0]) i++;
      const h = pts[i + 1][0] - pts[i][0], t = (x - pts[i][0]) / h, t2 = t * t, t3 = t2 * t;
      const y = (2 * t3 - 3 * t2 + 1) * pts[i][1] + (t3 - 2 * t2 + t) * h * m[i] + (-2 * t3 + 3 * t2) * pts[i + 1][1] + (t3 - t2) * h * m[i + 1];
      return Math.min(1, Math.max(0, y));
    };
  }

  const VS = `#version 300 es
in vec2 a; out vec2 v; void main(){ v=vec2(a.x*.5+.5,.5-a.y*.5); gl_Position=vec4(a,0.,1.); }`;
  const FS = `#version 300 es
precision highp float;
in vec2 v; out vec4 o;
uniform sampler2D img, lut; uniform highp sampler3D cube; uniform float lookAmt,lookN; uniform vec3 lookMin,lookMax; uniform mat3 geo; uniform float asp;
uniform float exposure,contrast,highlights,shadows,whites,blacks,temp,tint,vibrance,saturation,clarity,dehaze,sharpen,noise,vignette,grain,shHue,shAmt,hiHue,hiAmt;
uniform vec3 mx[8];
const float C[8]=float[8](0.,30.,60.,120.,180.,220.,270.,315.);
float lum(vec3 c){ return dot(c,vec3(.2126,.7152,.0722)); }
vec3 hsv(vec3 c){ vec4 K=vec4(0.,-1./3.,2./3.,-1.); vec4 p=mix(vec4(c.bg,K.wz),vec4(c.gb,K.xy),step(c.b,c.g)); vec4 q=mix(vec4(p.xyw,c.r),vec4(c.r,p.yzx),step(p.x,c.r)); float d=q.x-min(q.w,q.y); return vec3(abs(q.z+(q.w-q.y)/(6.*d+1e-6)),d/(q.x+1e-6),q.x); }
vec3 rgb(vec3 c){ vec3 p=abs(fract(c.xxx+vec3(1.,2./3.,1./3.))*6.-3.); return c.z*mix(vec3(1.),clamp(p-1.,0.,1.),c.y); }
vec3 soft(vec2 uv,float lod){ vec2 s=exp2(lod)/vec2(textureSize(img,0)); vec3 r=vec3(0.); float t=0.;
  for(int y=-1;y<=1;y++) for(int x=-1;x<=1;x++){ float w=(x==0?2.:1.)*(y==0?2.:1.); r+=w*textureLod(img,uv+vec2(x,y)*s,lod).rgb; t+=w; } return r/t; }
float hash(vec2 p){ vec3 q=fract(vec3(p.xyx)*.1031); q+=dot(q,q.yzx+33.33); return fract((q.x+q.y)*q.z); }
void main(){
  vec2 uv=(geo*vec3(v,1.)).xy; vec2 px=1./vec2(textureSize(img,0));
  vec3 c=texture(img,uv).rgb;
  if(noise>0.){ vec3 s=vec3(0.); float t=0.; for(int y=-2;y<=2;y++) for(int x=-2;x<=2;x++){ vec3 n=texture(img,uv+vec2(x,y)*px*1.3).rgb; vec3 d=n-c; float w=exp(-dot(d,d)*60.); s+=n*w; t+=w; } c=mix(c,s/t,noise); }
  if(sharpen>0.){ vec3 b=(texture(img,uv+vec2(px.x,0.)).rgb+texture(img,uv-vec2(px.x,0.)).rgb+texture(img,uv+vec2(0.,px.y)).rgb+texture(img,uv-vec2(0.,px.y)).rgb)*.25; c+=(texture(img,uv).rgb-b)*sharpen*2.; }
  float big=log2(max(1./px.x,1./px.y));
  vec3 wide=soft(uv,max(0.,big-5.5));
  if(clarity!=0.){ float l=lum(c); float mid=1.-abs(l*2.-1.)*.7; c+=(l-lum(wide))*clarity*mid*.8; }
  c=max(c,0.);
  if(dehaze!=0.){ float k=dehaze*.22; c=max((c-k)/(1.-k),0.); c=mix(vec3(lum(c)),c,1.+dehaze*.25); }
  float gain=exp2(exposure);
  vec3 L=pow(c,vec3(2.2))*gain;
  L*=vec3(1.+temp*.38,1.+temp*.03-tint*.2,1.-temp*.42)*vec3(1.+tint*.1,1.,1.+tint*.1);
  c=pow(max(L,0.),vec3(1./2.2));
  float wl=pow(lum(pow(wide,vec3(2.2)))*gain,1./2.2);
  c*=exp2(shadows*1.15*(1.-smoothstep(0.,.62,wl)));
  c*=exp2(highlights*.85*smoothstep(.35,1.,wl));
  c+=whites*.28*c*c; vec3 inv=1.-clamp(c,0.,1.); c+=blacks*.18*inv*inv*inv;
  c=mix(c,1.-exp(-(c-.8)*5.)*.2,step(.8,c)*clamp(exposure,0.,1.));
  c=clamp(c,0.,1.);
  c=contrast>0.?mix(c,c*c*(3.-2.*c),contrast):mix(c,.5+(c-.5)*.55,-contrast);
  c=vec3(texture(lut,vec2((c.r*255.+.5)/256.,.5)).r,texture(lut,vec2((c.g*255.+.5)/256.,.5)).r,texture(lut,vec2((c.b*255.+.5)/256.,.5)).r);
  vec3 h=hsv(c); float deg=h.x*360.; vec3 sh=vec3(0.);
  for(int i=0;i<8;i++){ float n=i==7?360.:C[i+1], p=i==0?-45.:C[i-1]; float d=deg-C[i]; if(d>180.) d-=360.; if(d<-180.) d+=360.;
    float w=d>=0.?1.-d/(n-C[i]):1.+d/(C[i]-p); sh+=mx[i]*clamp(w,0.,1.); }
  float gate=smoothstep(.04,.25,h.y);
  c=rgb(vec3(fract(h.x+sh.x*gate/12.),clamp(h.y*(1.+sh.y*gate),0.,1.),h.z)); c*=1.+sh.z*gate*.55*h.y;
  float s=hsv(clamp(c,0.,1.)).y, g=lum(c);
  c=mix(vec3(g),c,1.+vibrance*(1.-s)*.9); c=mix(vec3(g),c,1.+saturation);
  c+=(rgb(vec3(shHue/360.,1.,1.))-.5)*shAmt*.32*(1.-smoothstep(0.,.65,g));
  c+=(rgb(vec3(hiHue/360.,1.,1.))-.5)*hiAmt*.26*smoothstep(.35,1.,g);
  if(lookAmt>0.){ vec3 q=clamp((clamp(c,0.,1.)-lookMin)/(lookMax-lookMin),0.,1.); c=mix(c,texture(cube,(q*(lookN-1.)+.5)/lookN).rgb,lookAmt); }
  float d=length((v-.5)*1.4142); float vg=smoothstep(.3,1.05,d);
  c=vignette<0.?c*(1.+vignette*.85*vg):mix(c,vec3(1.),vignette*.7*vg);
  if(grain>0.) c+=(hash(gl_FragCoord.xy)-.5)*grain*.24*(1.-abs(g*2.-1.)*.6);
  o=vec4(clamp(c,0.,1.),1.);
}`;

  const canvas = document.createElement('canvas');
  let gl = canvas.getContext('webgl2', { preserveDrawingBuffer: true, antialias: false });
  let prog, U = {}, lutTex, maxTex = 0;
  const tex = new Map();
  function setup() {
    prog = gl.createProgram();
    [[gl.VERTEX_SHADER, VS], [gl.FRAGMENT_SHADER, FS]].forEach(([t, src]) => {
      const s = gl.createShader(t); gl.shaderSource(s, src); gl.compileShader(s);
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
      gl.attachShader(prog, s);
    });
    gl.linkProgram(prog); gl.useProgram(prog);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    const a = gl.getAttribLocation(prog, 'a'); gl.enableVertexAttribArray(a); gl.vertexAttribPointer(a, 2, gl.FLOAT, false, 0, 0);
    ['img', 'lut', 'cube', 'lookAmt', 'lookN', 'lookMin', 'lookMax', 'geo', 'mx', ...Object.keys(DEF).filter(k => !/^m\d/.test(k))].forEach(k => { U[k] = gl.getUniformLocation(prog, k); });
    lutTex = gl.createTexture();
    gl.uniform1i(U.img, 0); gl.uniform1i(U.lut, 1); gl.uniform1i(U.cube, 2);
    maxTex = gl.getParameter(gl.MAX_TEXTURE_SIZE);
  }
  if (gl) { try { setup(); } catch (err) { console.error(err); gl = null; } }

  function texture(id, img, small) {
    const key = id + (small ? ':s' : ':f');
    if (tex.has(key)) { const t = tex.get(key); tex.delete(key); tex.set(key, t); return t; }
    let src = img;
    if (small) {
      const k = 520 / Math.max(img.naturalWidth, img.naturalHeight);
      src = document.createElement('canvas'); src.width = Math.round(img.naturalWidth * k); src.height = Math.round(img.naturalHeight * k);
      const x = src.getContext('2d'); x.imageSmoothingQuality = 'high'; x.drawImage(img, 0, 0, src.width, src.height);
    } else {
      const full = [...tex.keys()].filter(k => k.endsWith(':f'));
      if (full.length > 3) { gl.deleteTexture(tex.get(full[0])); tex.delete(full[0]); }
    }
    const t = gl.createTexture();
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, src);
    gl.generateMipmap(gl.TEXTURE_2D);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    tex.set(key, t); return t;
  }

  /* ---- looks: imported 3D color tables ---- */
  const looks = new Map();
  const addLook = (id, table) => looks.set(id, table);
  function bindLook(e) {
    const l = e.look && looks.get(e.look.id);
    gl.uniform1f(U.lookAmt, l ? e.look.amount / 100 : 0); if (!l) return;
    gl.activeTexture(gl.TEXTURE2);
    if (l.tex) gl.bindTexture(gl.TEXTURE_3D, l.tex);
    else {
      l.tex = gl.createTexture(); gl.bindTexture(gl.TEXTURE_3D, l.tex);
      gl.texImage3D(gl.TEXTURE_3D, 0, gl.RGBA16F, l.size, l.size, l.size, 0, gl.RGBA, gl.FLOAT, l.data);
      gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      [gl.TEXTURE_WRAP_S, gl.TEXTURE_WRAP_T, gl.TEXTURE_WRAP_R].forEach((w) => gl.texParameteri(gl.TEXTURE_3D, w, gl.CLAMP_TO_EDGE));
      l.data = null;
    }
    gl.uniform1f(U.lookN, l.size); gl.uniform3fv(U.lookMin, l.min); gl.uniform3fv(U.lookMax, l.max);
  }

  /* Draws photo+edit onto a 2D canvas, `long` pixels on its longer side. */
  async function render(target, photo, e, long, opt = {}) {
    const img = await load(photo.id);
    if (opt.stale && opt.stale()) return null;
    const g = geometry(photo, e, opt.full);
    const w = Math.max(1, Math.round(g.ratio >= 1 ? long : long * g.ratio)), h = Math.max(1, Math.round(g.ratio >= 1 ? long / g.ratio : long));
    target.width = w; target.height = h;
    const ctx = target.getContext('2d');
    if (!gl) { // geometry only; adjustments need WebGL
      const m = g.m; ctx.save();
      const W = photo.w, H = photo.h, A = new DOMMatrix([m[0] * W / w, m[1] * H / w, m[3] * W / h, m[4] * H / h, m[6] * W, m[7] * H]).inverse();
      ctx.setTransform(A); ctx.drawImage(img, 0, 0, W, H); ctx.restore(); return { hist: null };
    }
    const t = texture(photo.id, img, long <= 420);
    canvas.width = w; canvas.height = h; gl.viewport(0, 0, w, h);
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, t);
    const f = curveFn(e.curve), lut = new Uint8Array(1024);
    for (let i = 0; i < 256; i++) lut.fill(Math.round(f(i / 255) * 255), i * 4, i * 4 + 4);
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, lutTex);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 256, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, lut);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.uniformMatrix3fv(U.geo, false, g.m);
    const mix = new Float32Array(24);
    for (const k in DEF) {
      const mm = /^m(\d)([hsl])$/.exec(k);
      if (mm) mix[mm[1] * 3 + 'hsl'.indexOf(mm[2])] = e.p[k] / 100;
      else gl.uniform1f(U[k], k === 'exposure' || k.endsWith('Hue') ? e.p[k] : e.p[k] / 100);
    }
    gl.uniform3fv(U.mx, mix); bindLook(e);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    ctx.drawImage(canvas, 0, 0);
    let hist = null;
    if (opt.hist) {
      const s = document.createElement('canvas'), k = 220 / Math.max(w, h);
      s.width = Math.max(1, w * k | 0); s.height = Math.max(1, h * k | 0);
      const sx = s.getContext('2d', { willReadFrequently: true }); sx.drawImage(canvas, 0, 0, s.width, s.height);
      const d = sx.getImageData(0, 0, s.width, s.height).data;
      hist = [0, 1, 2].map(() => new Float32Array(64));
      for (let i = 0; i < d.length; i += 4) for (let c = 0; c < 3; c++) hist[c][d[i + c] >> 2]++;
    }
    return { hist };
  }

  function withPreset(edit, preset, strength) {
    const e = clone(edit), s = strength / 100;
    if (preset.look) e.look = { ...preset.look, amount: Math.round(preset.look.amount * s) };
    if (!preset.p) return e; // a look sits on top of the existing edits
    e.p = { ...DEF };
    for (const k in preset.p) e.p[k] = k.endsWith('Hue') ? preset.p[k] : Math.round(preset.p[k] * s * 100) / 100;
    e.curve = (preset.curve || [[0, 0], [1, 1]]).map(([x, y]) => [x, x + (y - x) * s]);
    e.preset = preset.name; e.strength = strength;
    return e;
  }

  window.Engine = { MIX, DEF, newEdit, clone, isPristine, geometry, curveFn, render, withPreset, addLook, live: !!gl };
})();
