"""Gera o ícone do app (1024 x 1024, sem transparência). Desenho original:
bateria com um raio e uma porta USB-C embaixo, sobre fundo azul-petróleo.
Uso: python icone.py  ->  ../Sources/Assets.xcassets/AppIcon.appiconset/icon-1024.png
"""
from pathlib import Path
from PIL import Image, ImageDraw

S = 4                      # supersampling para bordas suaves
N = 1024 * S
img = Image.new("RGB", (N, N))
px = img.load()

# fundo: gradiente diagonal azul-petróleo -> quase preto
c0, c1 = (18, 92, 110), (8, 22, 34)
for y in range(N):
    for x in range(0, N, 8):
        t = (x + y) / (2 * N)
        c = tuple(int(c0[i] * (1 - t) + c1[i] * t) for i in range(3))
        for k in range(8):
            if x + k < N:
                px[x + k, y] = c

d = ImageDraw.Draw(img)

def r(v):  # coordenadas em pontos de 1024
    return int(v * S)

# corpo da bateria
d.rounded_rectangle([r(282), r(250), r(742), r(800)], radius=r(70), fill=(236, 242, 245))
d.rounded_rectangle([r(312), r(280), r(712), r(770)], radius=r(48), fill=(20, 48, 60))
# terminal
d.rounded_rectangle([r(432), r(196), r(592), r(262)], radius=r(22), fill=(236, 242, 245))
# nível (verde) até ~70%
d.rounded_rectangle([r(340), r(430), r(684), r(742)], radius=r(30), fill=(52, 199, 120))
# raio
raio = [(560, 300), (392, 556), (502, 556), (452, 760), (640, 470), (528, 470), (590, 300)]
d.polygon([(r(x), r(y)) for x, y in raio], fill=(255, 214, 64))
# porta USB-C (pílula) embaixo da bateria
d.rounded_rectangle([r(402), r(842), r(622), r(912)], radius=r(35), outline=(236, 242, 245), width=r(14))
d.rounded_rectangle([r(450), r(868), r(574), r(886)], radius=r(9), fill=(236, 242, 245))

out = Path(__file__).resolve().parent.parent / "Sources/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
out.parent.mkdir(parents=True, exist_ok=True)
img.resize((1024, 1024), Image.LANCZOS).save(out, "PNG")
print("gravado:", out)
