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
mkdir -p docs/play
blood build bloodofduty.root --emit cdylib --target wasm32-unknown-unknown -o docs/play/game.wasm
ls -l docs/play/game.wasm
