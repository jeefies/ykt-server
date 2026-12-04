#!/bin/sh
# Analyzes and tests the package, then compiles a standalone binary.
# Usage: ./build.sh [output]
set -e
cd "$(dirname "$0")"
dart pub get
dart analyze bin lib test
dart test
mkdir -p "$(dirname "${1:-build/ykt_server}")"
dart compile exe bin/ykt_server.dart -o "${1:-build/ykt_server}"
