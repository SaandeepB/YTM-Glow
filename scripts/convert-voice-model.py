# Makes Resources/SingerVoice.mlpackage. Only needed to change the model.
#   pip install torch torchaudio safetensors huggingface_hub coremltools
#   mkdir voice && cd voice, then download from JaesungHuh/voice-gender-classifier (MIT):
#     GitHub model.py               -> gender_model.py
#     Hugging Face model.safetensors (revision db12221) -> gender.safetensors
#   python ../scripts/convert-voice-model.py   # run inside that folder
import sys, math, numpy as np, torch, torch.nn as nn, torch.nn.functional as F, torchaudio, coremltools as ct
sys.path.insert(0,'.')
from safetensors.torch import load_file
from gender_model import ECAPA_gender
N=32768
base=ECAPA_gender(1024); base.load_state_dict(load_file('gender.safetensors')); base.eval()
class Net(nn.Module):
    """Waveform in, one score out (female minus male log-odds). The spectrogram is a fixed convolution, so Core ML needs no FFT."""
    def __init__(s):
        super().__init__(); s.m=base
        w=torch.zeros(512); w[56:456]=torch.hamming_window(400); n=torch.arange(512).float(); k=torch.arange(257).float()[:,None]
        s.register_buffer('re',(torch.cos(2*math.pi*k*n/512)*w)[:,None]); s.register_buffer('im',(torch.sin(2*math.pi*k*n/512)*w)[:,None])
        fb=torchaudio.functional.melscale_fbanks(257,20.,7600.,80,16000); s.register_buffer('fb',fb.T[:,:,None])
    def forward(s,x):
        x=torch.cat([x[:,1:2],x],1); x=(x[:,1:]-.97*x[:,:-1])[:,None]
        x=F.pad(x,(256,256),mode='reflect')
        p=F.conv1d(x,s.re,stride=160)**2+F.conv1d(x,s.im,stride=160)**2
        x=(F.conv1d(p,s.fb)+1e-6).log(); x=x-x.mean(-1,keepdim=True)
        m=s.m; x=m.bn1(m.relu(m.conv1(x))); x1=m.layer1(x); x2=m.layer2(x+x1); x3=m.layer3(x+x1+x2)
        x=m.relu(m.layer4(torch.cat((x1,x2,x3),1))); mu=x.mean(2,keepdim=True); sd=((x-mu)**2).sum(2,keepdim=True)/(x.shape[2]-1)
        T=205; g=torch.cat((x,mu.repeat(1,1,T),sd.clamp(min=1e-4).sqrt().repeat(1,1,T)),1)
        w=m.attention(g); mu=(x*w).sum(2); sg=((x**2*w).sum(2)-mu**2).clamp(min=1e-4).sqrt()
        x=m.fc7(m.relu(m.bn6(m.fc6(m.bn5(torch.cat((mu,sg),1)))))); return x[:,1:2]-x[:,0:1]
net=Net().eval(); torch.manual_seed(0)
t=torch.arange(N)/16000; xs=[torch.randn(1,N)*.1, (torch.sin(2*math.pi*220*t)*(1+torch.sin(6*t))*.2+torch.randn(N)*.01)[None]]
with torch.no_grad():
    for x in xs: l=base(x); print('orig',float(l[0,1]-l[0,0]),'port',float(net(x)))
    tr=torch.jit.trace(net,xs[1])
ml=ct.convert(tr,inputs=[ct.TensorType(name='audio',shape=(1,N),dtype=np.float32)],outputs=[ct.TensorType(name='score',dtype=np.float32)],minimum_deployment_target=ct.target.macOS14,compute_precision=ct.precision.FLOAT32,compute_units=ct.ComputeUnit.CPU_AND_GPU)
ml=ct.optimize.coreml.linear_quantize_weights(ml,ct.optimize.coreml.OptimizationConfig(ct.optimize.coreml.OpLinearQuantizerConfig(mode='linear_symmetric',dtype='int8',weight_threshold=4096)))
ml.author='Jaesung Huh (MIT License); converted for Lumioke'; ml.license='MIT'; ml.short_description='Male/female voice score for 2.048 s of 16 kHz audio. Positive = female.'
ml.save('SingerVoice.mlpackage')
for x in xs: print('coreml int8',ml.predict({'audio':x.numpy()})['score'])
