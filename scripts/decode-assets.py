#!/usr/bin/env python3
"""Decodifica iconos/QR/cartel/APK guardados como texto base64 en el repo.
El conector de subida solo acepta texto UTF-8; los binarios y el APK ya
firmado con la llave fija de Héctor viajan como base64 y GitHub Actions
los restaura antes de publicar Pages/Release. © 2026 Héctor Valencia."""
import base64, json, pathlib, sys
root = pathlib.Path(__file__).resolve().parent.parent
site = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else root / "_site"
site.mkdir(parents=True, exist_ok=True)
manifest = json.loads((root / "assets.b64.json").read_text(encoding="utf-8"))
for rel, encoded in manifest.items():
    target = site / rel
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(base64.b64decode(encoded))
    print("asset", rel, target.stat().st_size)
apk_b64 = root / "apk.b64"
if apk_b64.exists():
    apk = root / "mi-artista-virtual.apk"
    apk.write_bytes(base64.b64decode(apk_b64.read_text(encoding="utf-8")))
    print("apk", apk.stat().st_size)
