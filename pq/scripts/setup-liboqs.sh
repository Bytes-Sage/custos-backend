#!/usr/bin/env bash
# Installs liboqs 0.16.0 and writes liboqs-go.pc so CGO can find it.
#   Linux: builds from source into ~/.local (no sudo), library only, rpath baked in.
#   macOS: Homebrew.
# Afterwards add to your shell rc:
#   export PKG_CONFIG_PATH="$HOME/.local/lib/pkgconfig:$PKG_CONFIG_PATH" CGO_ENABLED=1
set -euo pipefail

PC_DIR="$HOME/.local/lib/pkgconfig"
mkdir -p "$PC_DIR"

case "$(uname -s)" in
  Linux)
    PREFIX="$HOME/.local"
    SRC=$(mktemp -d)
    git clone -q --depth 1 --branch 0.16.0 https://github.com/open-quantum-safe/liboqs.git "$SRC/liboqs"
    cmake -S "$SRC/liboqs" -B "$SRC/liboqs/build" -GNinja -DCMAKE_BUILD_TYPE=Release \
      -DBUILD_SHARED_LIBS=ON -DOQS_BUILD_ONLY_LIB=ON -DCMAKE_INSTALL_PREFIX="$PREFIX"
    cmake --build "$SRC/liboqs/build" --parallel
    cmake --install "$SRC/liboqs/build"
    rm -rf "$SRC"
    cat > "$PC_DIR/liboqs-go.pc" <<EOF
prefix=${PREFIX}
Name: liboqs-go
Description: Go bindings for liboqs
Version: 0.16.0
Cflags: -I\${prefix}/include
Libs: -L\${prefix}/lib -loqs -Wl,-rpath,\${prefix}/lib
EOF
    ;;
  Darwin)
    brew install liboqs pkgconf openssl@3
    PREFIX=$(brew --prefix)
    cat > "$PC_DIR/liboqs-go.pc" <<EOF
prefix=${PREFIX}
Name: liboqs-go
Description: Go bindings for liboqs
Version: 0.16.0
Cflags: -I\${prefix}/include
Ldflags: '-extldflags "-Wl,-stack_size -Wl,0x1000000"'
Libs: -L\${prefix}/lib -loqs -L\${prefix}/opt/openssl@3/lib -lcrypto
EOF
    ;;
  *) echo "unsupported OS" >&2; exit 1 ;;
esac

export PKG_CONFIG_PATH="$PC_DIR${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}" CGO_ENABLED=1
go clean -cache >/dev/null 2>&1 || true
echo "liboqs-go flags: $(pkg-config --cflags --libs liboqs-go)"
