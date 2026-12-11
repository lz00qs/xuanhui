"""Package the offline UI. Deliver original Figma icons together to limit HTTP connections."""
import gzip
import json
import sys
from pathlib import Path

root, output = map(Path, sys.argv[1:])
types = {'.html': 'text/html; charset=utf-8', '.css': 'text/css', '.js': 'text/javascript'}
assets = []
for file in sorted(root.iterdir()):
    if file.is_file():
        uri = '/' if file.name == 'index.html' else '/' + file.name
        assets.append((uri, types[file.suffix], file.read_bytes()))

icons = {file.stem: file.read_text() for file in sorted((root / 'icons').glob('*.svg'))}
assets.append(('/icons.json', 'application/json', json.dumps(icons).encode()))

entries = []
with output.open('w') as stream:
    stream.write('typedef struct { const char *uri, *type; const unsigned char *data; size_t size; } web_asset_t;\n')
    for index, (uri, mime, content) in enumerate(assets):
        name = f'asset_{index}'
        data = gzip.compress(content, mtime=0)
        stream.write(f'static const unsigned char {name}[] = {{\n')
        for offset in range(0, len(data), 24):
            stream.write(','.join(map(str, data[offset:offset+24])) + ',\n')
        stream.write('};\n')
        entries.append(f'{{"{uri}", "{mime}", {name}, sizeof({name})}}')
    stream.write('static const web_asset_t web_assets[] = {\n' + ',\n'.join(entries) + '\n};\n')
