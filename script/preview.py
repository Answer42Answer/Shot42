import base64, pathlib, subprocess, tempfile, os
P=pathlib.Path
os.chdir(P(__file__).resolve().parent.parent)
def data(p):
    return base64.b64encode(P(p).read_bytes()).decode()
with tempfile.TemporaryDirectory() as tmp:
    wasm=P(tmp)/'mask.wasm'
    subprocess.run(['clang','--target=wasm32','-ffreestanding','-nostdlib','-O3','-Wl,--no-entry','-Wl,--export=ss_fill','-Wl,--export=__heap_base','-I','Sources/Pixels/include','Sources/Pixels/Pixels.c','-o',wasm],check=True)
    html=P('Preview/Editor.template').read_text().replace('WASMCODE',data(wasm)).replace('ICON',data('Resources/SafeShot.iconset/icon_128x128.png'))
    P('Preview/Safe-Shot.html').write_text(html)
