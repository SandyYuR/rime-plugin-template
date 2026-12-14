#!/usr/bin/env bash
# Package one built engine (librime.so) into the shared release layout.
#
# Companion of lib/build-engine.sh: it reads the freshly fetched source trees,
# collects component commits and license files, and calls lib/package-engine.py.
#
# Required environment:
#   ZZE_ENGINE       evo | zhongzhou
#   ZZE_ABI          arm64-v8a | x86_64
#   ZZE_BUILD_ROOT   same value passed to lib/build-engine.sh
#   ZZE_LIBRARY      path of the librime.so produced by lib/build-engine.sh
#   ZZE_PACKAGE      output directory for the package
#   ZZE_NDK_VERSION  NDK version string recorded in the manifest
#   ZZE_CMAKE_VERSION CMake version string recorded in the manifest
# Optional:
#   ZZE_BOOST_LICENSE  path of the Boost license file (default: <build root>/boost-src/LICENSE_1_0.txt)
set -euo pipefail

engine=${ZZE_ENGINE:?ZZE_ENGINE is required}
abi=${ZZE_ABI:?ZZE_ABI is required}
build_root=${ZZE_BUILD_ROOT:?ZZE_BUILD_ROOT is required}
library=${ZZE_LIBRARY:?ZZE_LIBRARY is required}
package=${ZZE_PACKAGE:?ZZE_PACKAGE is required}
ndk_version=${ZZE_NDK_VERSION:?ZZE_NDK_VERSION is required}
cmake_version=${ZZE_CMAKE_VERSION:?ZZE_CMAKE_VERSION is required}

lib_dir=$(cd "$(dirname "$0")" && pwd)
src="$build_root/src-$engine"
boost_license=${ZZE_BOOST_LICENSE:-$build_root/boost-src/LICENSE_1_0.txt}
[ -f "$boost_license" ] || boost_license=$(ls "$build_root"/boost/LICENSE_1_0.txt "$build_root"/boost-src/LICENSE_1_0.txt 2>/dev/null | head -n 1 || true)

[ -f "$library" ] || { echo "Missing engine library at $library." >&2; exit 1; }
[ -d "$src/librime" ] || { echo "Missing fetched librime source at $src/librime." >&2; exit 1; }

rev() { git -C "$1" rev-parse HEAD; }

commit=$(rev "$src/librime")
version=$(sed -n 's/^set(rime_version[[:space:]]\+\([^ )]*\)).*/\1/p' "$src/librime/CMakeLists.txt" | head -n 1)
[ -n "$version" ] || { echo "Could not read rime_version from $src/librime/CMakeLists.txt." >&2; exit 1; }

components=(
  --component "librime=$commit"
  --component "leveldb=$(rev "$src/deps/leveldb")"
  --component "marisa-trie=$(rev "$src/deps/marisa-trie")"
  --component "yaml-cpp=$(rev "$src/deps/yaml-cpp")"
)
plugins=()
licenses=(
  --license-file "librime=$src/librime/LICENSE"
  --license-file "leveldb=$src/deps/leveldb/LICENSE"
  --license-file "marisa-trie=$src/deps/marisa-trie/COPYING.md"
  --license-file "yaml-cpp=$src/deps/yaml-cpp/LICENSE"
)

case "$engine" in
  evo)
    repository=https://github.com/amzxyz/librime-evo
    plugins=(--plugin lua --plugin evo-octagram)
    components+=(
      --component "librime-evo-lua=$(rev "$src/librime/plugins/lua")"
      --component "librime-evo-octagram=$(rev "$src/librime/plugins/evo-octagram")"
    )
    licenses+=(
      --license-file "librime-evo-lua=$src/librime/plugins/lua/LICENSE"
      --license-file "librime-evo-octagram=$src/librime/plugins/evo-octagram/LICENSE"
    )
    ;;
  zhongzhou)
    repository=https://github.com/SandyYuR/librime
    plugins=(--plugin lua --plugin octagram --plugin predict)
    components+=(
      --component "librime-lua=$(rev "$src/librime/plugins/lua")"
      --component "librime-octagram=$(rev "$src/librime/plugins/octagram")"
      --component "librime-predict=$(rev "$src/librime/plugins/predict")"
      --component "opencc=$(rev "$src/deps/opencc")"
    )
    licenses+=(
      --license-file "librime-lua=$src/librime/plugins/lua/LICENSE"
      --license-file "librime-octagram=$src/librime/plugins/octagram/LICENSE"
      --license-file "librime-predict=$src/librime/plugins/predict/LICENSE"
      --license-file "opencc=$src/deps/opencc/LICENSE"
    )
    ;;
  *)
    echo "Unknown engine: $engine (expected evo or zhongzhou)." >&2
    exit 2
    ;;
esac

if [ -f "$boost_license" ]; then
  licenses+=(--license-file "boost=$boost_license")
else
  echo "Skipping the Boost license: $boost_license not found." >&2
fi

rm -rf "$package"
mkdir -p "$package"

python3 "$lib_dir/package-engine.py" \
  --library "$library" \
  --output "$package" \
  --abi "$abi" \
  --engine-id "$engine" \
  --repository "$repository" \
  --commit "$commit" \
  --version "$version" \
  --ndk "$ndk_version" \
  --cmake "$cmake_version" \
  --soname librime.so \
  "${components[@]}" "${plugins[@]}" "${licenses[@]}"

echo "Packaged $engine $abi into $package (librime $version, $commit)"
