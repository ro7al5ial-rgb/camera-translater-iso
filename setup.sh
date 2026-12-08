#!/bin/bash
# Run once on a Mac with Xcode installed:  ./setup.sh
set -e
cd "$(dirname "$0")"
command -v brew >/dev/null || { echo "Install Homebrew first: https://brew.sh"; exit 1; }
command -v xcodegen >/dev/null || brew install xcodegen
command -v pod >/dev/null || brew install cocoapods
xcodegen generate
pod install --repo-update
open ARTranslator.xcworkspace
