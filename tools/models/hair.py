"""Converts MediaPipe's hair segmenter (hair_segmenter.tflite, Apache-2.0) to Core ML.
Like facemesh.py: reads the TFLite graph, runs it op by op in PyTorch (NCHW), traces it and converts with coremltools.
No TensorFlow needed. MediaPipe's three custom ops are rebuilt from standard ones:
- MaxPoolingWithArgmax2D (2x2, stride 2) is a max pool; its indices only feed the matching MaxUnpooling2D,
- MaxUnpooling2D puts each value back where the window's maximum was: a 2x nearest upsample, kept only where the
  pooled input equalled its window's maximum,
- Convolution2DTransposeBias is a transposed convolution with TF's SAME padding (the first 2H x 2W of the full output).
Input: `image` (1, 3, 512, 512) float RGB 0...1 (the app's MLTensors.rgbTensor layout); the model's fourth channel,
the previous video frame's mask, is zero for a photo. Output: `hair` (1, 1, 512, 512), the chance each pixel is hair.

    python hair.py hair_segmenter.tflite HairSegmenter.mlpackage [photo.jpg]   # with a photo: writes photo-hair.png"""
import sys, os, struct
import numpy as np
import torch
import torch.nn.functional as F
sys.path.insert(0, os.path.dirname(__file__))
import tflite_read as R  # noqa: E402

ADD, CONCAT, CONV, DW, PRELU, CUSTOM = 0, 2, 3, 4, 54, 32

def same_pad(x, k, s, d=(1, 1)):
    h, w = x.shape[2], x.shape[3]
    kh, kw = d[0] * (k[0] - 1) + 1, d[1] * (k[1] - 1) + 1
    ph = max((-(-h // s) - 1) * s + kh - h, 0)
    pw = max((-(-w // s) - 1) * s + kw - w, 0)
    return F.pad(x, (pw // 2, pw - pw // 2, ph // 2, ph - ph // 2))

def custom_names(path):
    buf = open(path, 'rb').read()
    m = R.T(buf, struct.unpack_from('<I', buf, 0)[0])
    codes = [oc.string(1) for oc in m.tables(1)]
    return [codes[op.scalar(0, 'I')] for op in m.tables(2)[0].tables(3)]

class Hair(torch.nn.Module):
    def __init__(self, path):
        super().__init__()
        g = R.load(path)
        self.g, self.names = g, custom_names(path)
        T = g['tensors']
        self.params = torch.nn.ParameterDict()
        for op in g['ops']:
            c, k, ins = op['code'], op['outputs'][0], op['inputs']
            name = self.names[g['ops'].index(op)]
            if c == CONV:
                w = T[ins[1]]['data'].astype(np.float32).transpose(0, 3, 1, 2)      # OHWI -> OIHW
                self._p(k, w, T[ins[2]]['data'])
            elif c == DW:
                w = T[ins[1]]['data'].astype(np.float32).transpose(3, 0, 1, 2)      # 1HWC -> C1HW
                self._p(k, w, T[ins[2]]['data'])
            elif c == CUSTOM and name == 'Convolution2DTransposeBias':
                w = T[ins[1]]['data'].astype(np.float32).transpose(3, 0, 1, 2)      # OHWI -> IOHW
                self._p(k, w, T[ins[2]]['data'])
            elif c == PRELU:
                a = T[ins[1]]['data'].astype(np.float32).reshape(-1)
                self.params[f"a{k}"] = torch.nn.Parameter(torch.tensor(a).view(1, -1, 1, 1), requires_grad=False)

    def _p(self, k, w, b):
        self.params[f"w{k}"] = torch.nn.Parameter(torch.tensor(w), requires_grad=False)
        self.params[f"b{k}"] = torch.nn.Parameter(torch.tensor(b.astype(np.float32)), requires_grad=False)

    def forward(self, rgb):
        g = self.g
        x = torch.cat([rgb, torch.zeros_like(rgb[:, :1])], 1)
        v = {g['inputs'][0]: x}
        pooled_from = {}   # an argmax "indices" tensor -> (the pool's input, its output)
        for n, op in enumerate(g['ops']):
            c, i, o, opt, name = op['code'], op['inputs'], op['outputs'], op['opt'], self.names[n]
            if c in (CONV, DW):
                w, b = self.params[f"w{o[0]}"], self.params[f"b{o[0]}"]
                if c == CONV:
                    pad, sw, sh, a, dw, dh = opt.scalar(0, 'b'), opt.scalar(1, 'i'), opt.scalar(2, 'i'), opt.scalar(3, 'b'), opt.scalar(4, 'i', 1), opt.scalar(5, 'i', 1)
                else:
                    pad, sw, sh, a, dw, dh = opt.scalar(0, 'b'), opt.scalar(1, 'i'), opt.scalar(2, 'i'), opt.scalar(4, 'b'), opt.scalar(5, 'i', 1), opt.scalar(6, 'i', 1)
                assert a == 0
                y = v[i[0]]
                if pad == 0: y = same_pad(y, (w.shape[2], w.shape[3]), sh, (dh, dw))
                v[o[0]] = F.conv2d(y, w, b, stride=(sh, sw), dilation=(dh, dw), groups=1 if c == CONV else y.shape[1])
            elif c == PRELU:
                y = v[i[0]]
                v[o[0]] = torch.where(y >= 0, y, y * self.params[f"a{o[0]}"])
            elif c == ADD:
                assert not opt or opt.scalar(0, 'b') == 0
                v[o[0]] = v[i[0]] + v[i[1]]
            elif c == CONCAT:
                v[o[0]] = torch.cat([v[k] for k in i], 1)   # NHWC axis -1 is NCHW axis 1
            elif name == 'MaxPoolingWithArgmax2D':
                x_in = v[i[0]]
                v[o[0]] = F.max_pool2d(x_in, 2, 2)
                pooled_from[o[1]] = (x_in, v[o[0]])
            elif name == 'MaxUnpooling2D':
                x_in, out = pooled_from[i[1]]
                up = F.interpolate(v[i[0]], scale_factor=2, mode='nearest')
                at_max = (F.interpolate(out, scale_factor=2, mode='nearest') == x_in).float()
                v[o[0]] = up * at_max
            elif name == 'Convolution2DTransposeBias':
                w, b = self.params[f"w{o[0]}"], self.params[f"b{o[0]}"]
                y = v[i[0]]
                h, wd = y.shape[2], y.shape[3]
                v[o[0]] = F.conv_transpose2d(y, w, b, stride=2)[:, :, :2 * h, :2 * wd]
            else:
                raise ValueError(f"op {c} {name}")
        logits = v[g['outputs'][0]]
        return torch.softmax(logits, 1)[:, 1:2]

if __name__ == '__main__':
    src, dst = sys.argv[1], sys.argv[2]
    m = Hair(src).eval()
    if len(sys.argv) > 3:
        from PIL import Image
        img = Image.open(sys.argv[3]).convert('RGB').resize((512, 512))
        t = torch.tensor(np.asarray(img, np.float32) / 255).permute(2, 0, 1)[None]
        with torch.no_grad():
            p = m(t)[0, 0].numpy()
        out = os.path.splitext(sys.argv[3])[0].split('/')[-1] + '-hair.png'
        Image.fromarray((p * 255).astype(np.uint8)).save(out)
        print('hair fraction', float((p > 0.5).mean()), 'saved', out)
    import coremltools as ct
    ex = torch.rand(1, 3, 512, 512)
    with torch.no_grad():
        tr = torch.jit.trace(m, ex)
    ml = ct.convert(tr, inputs=[ct.TensorType(name='image', shape=(1, 3, 512, 512))], outputs=[ct.TensorType(name='hair')],
                    minimum_deployment_target=ct.target.iOS17, compute_precision=ct.precision.FLOAT16)
    ml.short_description = 'MediaPipe hair segmenter (Apache-2.0): the chance each pixel of a 512x512 photo is hair'
    ml.save(dst)
    print('saved', dst)
