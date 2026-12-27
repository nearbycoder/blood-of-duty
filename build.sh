#!/bin/sh
# Compiles the game to docs/play/game.wasm. Needs Blood (https://blood-lang.org) and LLVM's wasm-ld.
set -eu
cd "$(dirname "$0")"
PATH="$HOME/.blood/bin:$PATH"
for d in /opt/homebrew/opt/lld/bin /opt/homebrew/opt/lld@22/bin; do
    [ -d "$d" ] && PATH="$PATH:$d"
done
for d in /opt/homebrew/opt/llvm/bin /opt/homebrew/opt/llvm@22/bin; do
    # Apple's clang has no WebAssembly backend.
    [ -z "${BLOOD_CC:-}" ] && [ -x "$d/clang" ] && export BLOOD_CC="$d/clang"
done
export PATH
# package.blood pins the compiler and `blood` switches to it, unless BLOOD_TOOLCHAIN says otherwise.
want=$(sed -n 's/^ *toolchain: "\(.*\)".*/\1/p' package.blood)
have=$(blood --version | cut -d' ' -f2)
if [ -z "$want" ] || [ "$have" != "$want" ]; then
    echo "build.sh: package.blood asks for Blood ${want:-(no version)}, but this is $have. Run: blood toolchain install $want, and unset BLOOD_TOOLCHAIN." >&2
    exit 1
fi
mkdir -p docs/play
blood build bloodofduty.root --emit cdylib --target wasm32-unknown-unknown -o docs/play/game.wasm
ls -l docs/play/game.wasm
