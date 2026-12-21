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
for f in Sources/Fillm/**/*.swift; do
  case ${f:t} in main.swift|AppDelegate.swift|WindowCheck.swift|PermissionCheck.swift) ;; *) cp $f $package/Sources/Fillm ;; esac
done
cp evals/generator/*.swift $package/Sources/Fillm
sed -i '' 's/\.swiftLanguageMode(\.v5)/.swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals")/' $package/Package.swift
swift build -c release --package-path $package
cp "$(swift build -c release --package-path $package --show-bin-path)/Fillm" build/generate
