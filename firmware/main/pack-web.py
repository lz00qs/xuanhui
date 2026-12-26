"""Package the offline UI. Deliver original Figma icons together to limit HTTP connections."""
import gzip
import json
import sys
from pathlib import Path

root, output = map(Path, sys.argv[1:3])
project = sys.argv[3] if len(sys.argv) > 3 else 'xuanhui-hub'
if project not in ('xuanhui-hub', 'xuanhui-ble-lab'):
    raise ValueError(f'Unknown firmware project: {project}')
types = {'.html': 'text/html; charset=utf-8', '.css': 'text/css', '.js': 'text/javascript'}
assets = []
for file in sorted(root.iterdir()):
    if file.is_file():
        uri = '/' if file.name == 'index.html' else '/' + file.name
        content = file.read_bytes()
        if file.name == 'xuanhui-hub.js' and project == 'xuanhui-ble-lab':
            production_id = b'const projectId = "xuanhui-hub",'
            if content.count(production_id) != 1:
                raise ValueError('Web firmware project check not found')
            content = content.replace(production_id, b'const projectId = "xuanhui-ble-lab",')
            content = content.replace(b'xuanhui-hub-v<', b'xuanhui-ble-lab-<')
        assets.append((uri, types[file.suffix], content))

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
