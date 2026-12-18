#!/bin/bash
# Build Agent2API.fpk (unsigned, for manual install on your own fnOS).
# The fpk only contains the wrapper scripts; Agent2API itself is downloaded
# from the official CDN at install time.
set -eu
cd "$(dirname "$0")"
FNPACK_VERSION="1.3.4"
case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)  ASSET="fnpack-${FNPACK_VERSION}-linux-amd64" ;;
    Linux-aarch64|Linux-arm*) ASSET="fnpack-${FNPACK_VERSION}-linux-arm" ;;
    Darwin-x86_64) ASSET="fnpack-${FNPACK_VERSION}-darwin-amd64" ;;
    Darwin-arm64)  ASSET="fnpack-${FNPACK_VERSION}-darwin-arm64" ;;
    *) echo "Unsupported platform: $(uname -s)-$(uname -m)" >&2; exit 1 ;;
esac
mkdir -p .tools dist
for f in assets/icon_64.png assets/icon_256.png; do
    [ -f "$f" ] || { echo "Missing icon: $f" >&2; exit 1; }
done
cp -f assets/icon_64.png Agent2API/ICON.PNG
cp -f assets/icon_256.png Agent2API/ICON_256.PNG
mkdir -p Agent2API/app/ui/images
cp -f assets/icon_64.png Agent2API/app/ui/images/icon_64.png
cp -f assets/icon_256.png Agent2API/app/ui/images/icon_256.png
chmod 755 Agent2API/cmd/* Agent2API/app/lib/common.sh build.sh
if [ ! -x ".tools/fnpack" ]; then
    echo "Downloading fnpack ${FNPACK_VERSION}..."
    curl -fsSL -o ".tools/fnpack" "https://static2.fnnas.com/fnpack/${ASSET}"
    chmod +x ".tools/fnpack"
fi
rm -f Agent2API.fpk
.tools/fnpack build --nosign --directory Agent2API
VERSION="$(grep '^version=' Agent2API/manifest | cut -d= -f2)"
OUT="dist/Agent2API-${VERSION}.fpk"
mv -f Agent2API.fpk "$OUT"
ls -lh "$OUT"
(cd dist && sha256sum "Agent2API-${VERSION}.fpk" > "Agent2API-${VERSION}.fpk.sha256")
cat "dist/Agent2API-${VERSION}.fpk.sha256"
