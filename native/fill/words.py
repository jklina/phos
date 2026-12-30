# How Fill-words.bin was made: what the model is asked, put through its text model. It never changes, so the
# app doesn't need that model, another 8 GB. Needs torch, diffusers and all of black-forest-labs/FLUX.2-klein-4B.
#   python words.py MODEL-FOLDER Fill-words.bin
import sys
import numpy as np
import torch
from diffusers import Flux2KleinPipeline

ASK = ("Remove the solid gray shape and show only the empty background that was behind it, continuing the "
       "surrounding surfaces. Do not add any people, animals, vehicles or new objects. Keep everything else exactly the same.")
pipe = Flux2KleinPipeline.from_pretrained(sys.argv[1], torch_dtype=torch.bfloat16, local_files_only=True).to("mps")
words, _ = pipe.encode_prompt(prompt=ASK, device="mps", max_sequence_length=512)
open(sys.argv[2], "wb").write(words[0].detach().float().cpu().numpy().astype(np.float16).tobytes())  # 512 by 7680
