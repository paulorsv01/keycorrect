#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
destination="$1"
cache="$root/.build/grammar"
mkdir -p "$cache" "$destination"

download() {
    local file="$1" url="$2" sha="$3"
    if [[ ! -f "$file" ]]; then
        curl -fLsS --retry 2 "$url" -o "$file.partial"
        if ! printf '%s  %s\n' "$sha" "$file.partial" | shasum -a 256 -c -; then
            rm -f "$file.partial"
            return 1
        fi
        mv "$file.partial" "$file"
    fi
    printf '%s  %s\n' "$sha" "$file" | shasum -a 256 -c -
}

temurin_release="https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.21.1%2B2"
jdk="${KEYCORRECT_JDK_DIR:-$cache/jdk-17.0.21.1+2/Contents/Home}"
if [[ ! -x "$jdk/bin/javac" ]]; then
    download "$cache/jdk.tar.gz" "$temurin_release/OpenJDK17U-jdk_aarch64_mac_hotspot_17.0.21.1_2.tar.gz" \
        2a88ccb044a8fb00957be93245da6357c11b55717511509d147cbcc5d93b2109
    tar -xzf "$cache/jdk.tar.gz" -C "$cache"
fi
runtime="${KEYCORRECT_JRE_DIR:-$cache/jdk-17.0.21.1+2-jre}"
if [[ ! -x "$runtime/Contents/Home/bin/java" ]]; then
    download "$cache/jre.tar.gz" "$temurin_release/OpenJDK17U-jre_aarch64_mac_hotspot_17.0.21.1_2.tar.gz" \
        398046289ca1acef2d3800d74c55a31f08b2fee32a17ee7c1c4e4ad7489f8311
    tar -xzf "$cache/jre.tar.gz" -C "$cache"
fi

test -x "$jdk/bin/javac"
test -x "$runtime/Contents/Home/bin/java"
dependencies="${KEYCORRECT_LANGUAGETOOL_LIBS:-$cache/pt-libs}"
if [[ ! -f "$dependencies/language-pt-6.6.jar" ]]; then
    maven="$cache/apache-maven-3.9.9/bin/mvn"
    if [[ ! -x "$maven" ]]; then
        download "$cache/maven.tar.gz" \
            "https://repo.maven.apache.org/maven2/org/apache/maven/apache-maven/3.9.9/apache-maven-3.9.9-bin.tar.gz" \
            7a9cdf674fc1703d6382f5f330b3d110ea1b512b51f1652846d9e4e8a588d766
        tar -xzf "$cache/maven.tar.gz" -C "$cache"
    fi
    JAVA_HOME="$jdk" "$maven" -B -q -f "$root/Sources/LanguageToolWorker/pom.xml" \
        -Dmaven.repo.local="$cache/maven-repo" -DoutputDirectory="$dependencies" \
        org.apache.maven.plugins:maven-dependency-plugin:3.8.1:copy-dependencies
fi
"$jdk/bin/javac" --release 17 -cp "$dependencies/*" -d "$destination" \
    "$root"/Sources/LanguageToolWorker/*.java
ditto "$dependencies" "$destination/libs"
ditto "$root/Resources/LanguageToolLicenses" "$destination/licenses"
ditto "$runtime" "$destination/runtime"
