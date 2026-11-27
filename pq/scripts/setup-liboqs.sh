#!/usr/bin/env bash
# Installs liboqs 0.16.x and writes a liboqs-go.pc so CGO can find it.
# Usage: source scripts/setup-liboqs.sh   (sourcing keeps the exported env vars)
set -euo pipefail

PC_DIR="$HOME/.local/lib/pkgconfig"
mkdir -p "$PC_DIR"

install_from_source() {
  local prefix=/usr/local tmp
  tmp=$(mktemp -d)
  git clone --depth 1 --branch 0.16.0 https://github.com/open-quantum-safe/liboqs.git "$tmp/liboqs"
  cmake -S "$tmp/liboqs" -B "$tmp/liboqs/build" -GNinja -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=ON -DCMAKE_INSTALL_PREFIX="$prefix"
  cmake --build "$tmp/liboqs/build" --parallel
  sudo cmake --install "$tmp/liboqs/build"
  sudo ldconfig
  PREFIX=$prefix
}

case "$(uname -s)" in
  Darwin)
    brew install liboqs pkgconf openssl@3
    PREFIX=$(brew --prefix)
    EXTRA_LIBS="-L${PREFIX}/opt/openssl@3/lib -lcrypto"
    LDFLAGS_LINE="Ldflags: '-extldflags \"-Wl,-stack_size -Wl,0x1000000\"'"
    export DYLD_LIBRARY_PATH="${PREFIX}/lib${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
    ;;
  Linux)
    EXTRA_LIBS=""; LDFLAGS_LINE=""
    if command -v yay >/dev/null || command -v paru >/dev/null; then   # Arch: AUR ships 0.16.0
      $(command -v yay || command -v paru) -S --needed liboqs
      PREFIX=/usr
    else
      install_from_source
      export LD_LIBRARY_PATH="${PREFIX}/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    fi
    ;;
  *) echo "unsupported OS" >&2; exit 1 ;;
esac

cat > "$PC_DIR/liboqs-go.pc" <<EOF
prefix=${PREFIX}
Name: liboqs-go
Description: Go bindings for liboqs
Version: 0.16.0
Cflags: -I\${prefix}/include
${LDFLAGS_LINE}
Libs: -L\${prefix}/lib -loqs ${EXTRA_LIBS}
EOF

export PKG_CONFIG_PATH="$PC_DIR${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
export CGO_ENABLED=1
go clean -cache >/dev/null 2>&1 || true

echo "liboqs: $(pkg-config --modversion liboqs 2>/dev/null || echo '?')"
echo "liboqs-go flags: $(pkg-config --cflags --libs liboqs-go)"
echo "Add to your shell rc:  export PKG_CONFIG_PATH=\"$PC_DIR:\$PKG_CONFIG_PATH\" CGO_ENABLED=1"
