# train.py DINO WORK : trains the model that tells pets apart, says how good it is, and saves it for Core ML.
#   DINO   facebook/dinov2-small, revision ed25f3a31f01632728cabb09d1542f84ab7b0056
#   WORK   all.txt, the photos as .../cats/ID_*.jpg or .../dogs/ID_*.jpg; crops.txt and crops/ made from it by crop.m
# 30% of the animals are kept out of the training; the results are for those.
import sys, os, time, numpy as np, torch, torch.nn.functional as F
from PIL import Image
from concurrent.futures import ThreadPoolExecutor
from transformers import AutoModel
dino, work = sys.argv[1:3]
paths = open(f'{work}/all.txt').read().split()
best = {}   # the largest animal of each photo
for l in open(f'{work}/crops.txt'):
    n, k, kind, w, h = l.split()
    if int(k) >= 0 and float(w) * float(h) > best.get(int(n), (0,))[0]: best[int(n)] = (float(w) * float(h), k, kind)
rows = []
for n, (_, k, kind) in sorted(best.items()):
    cat = '/cats/' in paths[n]
    if (kind == 'Cat') == cat: rows.append(('cd'[not cat] + os.path.basename(paths[n]).split('_')[0], cat, f'{work}/crops/{n}_{k}.jpg'))
who = np.unique([r[0] for r in rows], return_inverse=True)[1]
cat = np.array([r[1] for r in rows])
with ThreadPoolExecutor(8) as ex: pics = np.stack(list(ex.map(lambda r: np.asarray(Image.open(r[2]).convert('RGB')), rows)))
test = np.isin(who, np.random.default_rng(0).permutation(who.max() + 1)[:int((who.max() + 1) * .3)])

dev = 'mps'
torch.manual_seed(0)
net = AutoModel.from_pretrained(dino, local_files_only=True).to(dev)
mean, sd = (torch.tensor(v, device=dev).view(1, 3, 1, 1) for v in ([.485, .456, .406], [.229, .224, .225]))
def raw(x): h = net(x).last_hidden_state; return torch.cat([h[:, 0], h[:, 1:].mean(1)], 1)
def every(f):
    with torch.no_grad(): x = np.concatenate([f((torch.from_numpy(pics[i:i + 128]).to(dev).permute(0, 3, 1, 2).float() / 255 - mean) / sd).cpu().numpy() for i in range(0, len(pics), 128)])
    return x / np.linalg.norm(x, axis=1, keepdims=True)
# Near copies of an earlier photo of the same animal would make it look better than it is.
plain = every(raw); copy = np.zeros(len(rows), bool)
for i in range(len(rows)):
    j = [j for j in range(max(0, i - 60), i) if who[j] == who[i] and not copy[j]]
    copy[i] = bool(j) and (plain[j] @ plain[i]).max() > .97

def report(name, E):
    rng = np.random.default_rng(3)
    for kind, m in (('cats', cat), ('dogs', ~cat)):
        ix = np.where(test & m & ~copy)[0]; y = who[ix]; Z = E[ix]; pets = np.where(np.bincount(y) >= 6)[0]; first = []; at = {t: [0, 0, 0] for t in (.4, .45, .5, .55, .6)}
        for p in pets:
            own = rng.permutation(np.where(y == p)[0]); s = (Z[own[:3]] @ Z.T).mean(0); s[own[:3]] = -9; k = len(own) - 3
            first.append((y[np.argsort(-s)[:k]] == p).mean())
            for t, c in at.items(): c[0] += ((s >= t) & (y == p)).sum(); c[1] += (s >= t).sum(); c[2] += k
        print(f'{name}, {len(pets)} {kind} named with 3 photos each, among {len(ix)}: best guesses right {np.mean(first):.2f};', ', '.join(f'from {t} finds {a / c:.2f}, right {a / max(1, b):.2f}' for t, (a, b, c) in at.items()), flush=True)
report('before training', plain)

tr = np.where(~test & ~copy)[0]; y = np.unique(who[tr], return_inverse=True)[1]
for p in net.parameters(): p.requires_grad = False
part = [p for b in net.encoder.layer[-5:] for p in b.parameters()] + list(net.layernorm.parameters())
for p in part: p.requires_grad = True
head = torch.nn.Linear(768, 256, bias=False).to(dev)
W = torch.nn.Parameter(torch.randn(y.max() + 1, 256, device=dev))
steps = 1300
opt = torch.optim.AdamW([{'params': part, 'lr': 2e-5}, {'params': [*head.parameters(), W], 'lr': 1e-3}], weight_decay=.05)
plan = torch.optim.lr_scheduler.OneCycleLR(opt, [2e-5, 1e-3], total_steps=steps, pct_start=.1)
g = np.random.default_rng(0); often = 1 / np.sqrt(np.bincount(y)[y]); often /= often.sum(); t0 = time.time()
r = lambda a, b, *s: torch.tensor(g.uniform(a, b, s), device=dev, dtype=torch.float32)
net.train()
for i in range(steps):
    n = 96; b = g.choice(len(tr), n, p=often); x = torch.from_numpy(pics[tr[b]]).to(dev).permute(0, 3, 1, 2).float() / 255
    # Cut, mirrored, turned, and in another light.
    s, a, flip = r(.6, 1, n), r(-.25, .25, n), torch.tensor(g.choice([-1, 1], n), device=dev, dtype=torch.float32)
    m = torch.stack([torch.stack([s * flip * a.cos(), -s * a.sin(), (1 - s) * r(-1, 1, n)], 1), torch.stack([s * flip * a.sin(), s * a.cos(), (1 - s) * r(-1, 1, n)], 1)], 1)
    x = F.grid_sample(x, F.affine_grid(m, x.shape, align_corners=False), align_corners=False, padding_mode='border') * r(.6, 1.4, n, 1, 1, 1)
    mid = x.mean((1, 2, 3), keepdim=True); x = ((x - mid) * r(.7, 1.3, n, 1, 1, 1) + mid) * r(.88, 1.12, n, 3, 1, 1)
    t = torch.tensor(y[b], device=dev); c = F.normalize(head(raw((x.clamp(0, 1) - mean) / sd)), dim=1) @ F.normalize(W, dim=1).T
    loss = F.cross_entropy((c - .25 * F.one_hot(t, c.shape[1])) * 24, t)
    opt.zero_grad(); loss.backward(); torch.nn.utils.clip_grad_norm_(part, 1.); opt.step(); plan.step()
    if i % 100 == 0: print(i, round(loss.item(), 2), round(time.time() - t0), 's', flush=True)
net.eval()
report('trained', every(lambda x: head(raw(x))))
torch.save({'m': net.state_dict(), 'head': head.state_dict()}, f'{work}/pets.pt')
