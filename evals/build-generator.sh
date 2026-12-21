#!/bin/zsh
# Builds build/generate from the app's own packaging code, as a package of its own,
# because the app's code needs FluidAudio.
set -e
cd "${0:a:h}/.."
package=build/generator
mkdir -p $package
rm -rf $package/Sources
mkdir -p $package/Sources/Fillm
cp Package.swift Package.resolved $package
# Everything but the app itself, and the checks that drive it.
for f in Sources/Fillm/**/*.swift; do
  if [[ ${f:t} != main.swift ]] && ! grep -q AppDelegate $f; then cp $f $package/Sources/Fillm; fi
done
cp evals/generator/*.swift $package/Sources/Fillm
swift build -c release --package-path $package
cp "$(swift build -c release --package-path $package --show-bin-path)/Fillm" build/generate
