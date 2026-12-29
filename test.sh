#!/bin/sh
# Compiles and tests. The tests call ./bloodtree, so it is compiled first.
cd "$(dirname "$0")" && PATH=$HOME/.blood/bin:$PATH && blood build bloodtree.main --release -o ./bloodtree && blood test --timeout 120 "$@"
