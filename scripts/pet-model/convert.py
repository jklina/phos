# convert.py DINO WEIGHTS OUT : the trained network as Core ML, 224x224 RGB from 0 to 1 in, 512 numbers out (half of them 0)
import sys, torch, numpy as np, coremltools as ct, coremltools.optimize.coreml as opt
from transformers import AutoModel
# coremltools 9 wants torch 2.7 and transformers 4; train.py ran with transformers 5, which calls the layers something else.
old=lambda k:k.replace('.q_proj','.attention.query').replace('.k_proj','.attention.key').replace('.v_proj','.attention.value').replace('.o_proj','.output.dense')
w=torch.load(sys.argv[2],map_location='cpu'); m=AutoModel.from_pretrained(sys.argv[1],local_files_only=True,attn_implementation='eager').eval(); m.load_state_dict({old(k):v for k,v in w['m'].items()})
class N(torch.nn.Module):
    def __init__(s):
        super().__init__(); s.m=m; s.h=torch.nn.Linear(768,256,bias=False); s.h.load_state_dict(w['head']); s.register_buffer('mean',torch.tensor([.485,.456,.406]).view(1,3,1,1)); s.register_buffer('sd',torch.tensor([.229,.224,.225]).view(1,3,1,1))
        pe=m.embeddings.interpolate_pos_encoding(torch.zeros(1,257,384),224,224).detach(); s.m.embeddings.interpolate_pos_encoding=lambda *a:pe
    def forward(s,x):
        h=s.m((x-s.mean)/s.sd).last_hidden_state; e=s.h(torch.cat([h[:,0],h[:,1:].mean(1)],1)); return torch.cat([e,torch.zeros(1,256)],1)
n=N().eval(); x=torch.rand(1,3,224,224)
with torch.no_grad(): t=torch.jit.trace(n,x); ref=n(x).numpy()[0]
c=ct.convert(t,inputs=[ct.TensorType('data',x.shape)],outputs=[ct.TensorType('embedding')],minimum_deployment_target=ct.target.macOS14,compute_precision=ct.precision.FLOAT16)
q=opt.linear_quantize_weights(c,opt.OptimizationConfig(opt.OpLinearQuantizerConfig(mode='linear_symmetric',weight_threshold=2048)))
cos=lambda a,b:float(a@b/np.linalg.norm(a)/np.linalg.norm(b))
for name,k in (('16 bit',c),('8 bit',q)): print(name,cos(ref,k.predict({'data':x.numpy()})['embedding'][0]))
q.save(sys.argv[3])
