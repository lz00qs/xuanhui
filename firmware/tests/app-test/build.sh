#!/bin/sh
# Build only. Never select a serial port or upload an image automatically.
set -eu
cd "$(dirname "$0")/../.."
dir=build/app-test
for variant in b r a; do
    idf.py -B "$dir" -DXH_APP_TEST="$variant" build
    python -B tests/ota/test-image.py "$dir/xuanhui-hub.bin"
    python -B -c '
import ota, sys
version = ota.image_version(ota.APP_TEST_IMAGE.read_bytes())
if not version.endswith("-app-test-" + sys.argv[1]):
    sys.exit("Wrong App test variant: " + version)
print("Verified", version)
' "$variant"
done
# A remains selected for idf.py flash. The merged USB image includes gaps
# filled with 0xff (including NVS) and is only for a dedicated blank module.
(cd "$dir" && python -m esptool --chip esp32c3 merge-bin -o xuanhui-app-test-usb-a.bin @flash_args)
python -B tests/app-test/package.py
