# 生成 OTA 升级包：把客户端 app 目录（含 1211Remote.exe / dll / data）打成 zip，
# 包内文件直接位于根目录（解压即 payload），并打印 sha256 供核对。
# 用法: python scripts/make_ota_zip.py <app目录> <输出zip>
import hashlib
import os
import sys
import zipfile

if len(sys.argv) < 3:
    sys.exit('用法: python scripts/make_ota_zip.py <app目录> <输出zip>')
src_root = os.path.abspath(sys.argv[1])
out_zip = os.path.abspath(sys.argv[2])
if not os.path.isfile(os.path.join(src_root, '1211Remote.exe')):
    sys.exit('目录里没有 1211Remote.exe，不是客户端 app 目录: ' + src_root)

n = 0
with zipfile.ZipFile(out_zip, 'w', zipfile.ZIP_DEFLATED, compresslevel=6) as z:
    for dp, dn, fn in os.walk(src_root):
        for f in sorted(fn):
            full = os.path.join(dp, f)
            rel = os.path.relpath(full, src_root).replace(os.sep, '/')
            z.write(full, rel)
            n += 1

h = hashlib.sha256()
with open(out_zip, 'rb') as fp:
    for chunk in iter(lambda: fp.read(1 << 20), b''):
        h.update(chunk)
print('entries:', n)
print('size:', os.path.getsize(out_zip), 'bytes (', round(os.path.getsize(out_zip) / 1048576, 1), 'MB )')
print('sha256:', h.hexdigest())
