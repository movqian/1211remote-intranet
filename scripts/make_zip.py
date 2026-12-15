import os, sys, zipfile

src_root = sys.argv[1]          # 要打包的目录（其名字会作为压缩包内的根目录）
out_zip = sys.argv[2]

src_root = os.path.abspath(src_root)
base_name = os.path.basename(src_root)

files = []
for dirpath, dirnames, filenames in os.walk(src_root):
    for d in dirnames:
        files.append(os.path.join(dirpath, d))
    for f in filenames:
        files.append(os.path.join(dirpath, f))

with zipfile.ZipFile(out_zip, 'w', zipfile.ZIP_DEFLATED, compresslevel=6) as z:
    # 先写目录项，保证空目录也在包里
    for path in sorted(files):
        rel = os.path.relpath(path, src_root)
        arc = base_name + '/' + rel.replace(os.sep, '/')
        if os.path.isdir(path):
            z.writestr(zipfile.ZipInfo(arc + '/'), b'')
        else:
            z.write(path, arc)

print('entries:', len(files))
print('size MB:', round(os.path.getsize(out_zip) / 1048576, 1))
