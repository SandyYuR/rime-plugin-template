#!/usr/bin/env bash
# Build one external Rime engine (librime.so) for one Android ABI.
#
# Sources are fetched fresh from the upstream default branch on every run, so a
# CI run always follows the newest librime, plugin and dependency commits. There
# is deliberately no vendored lock file here.
#
# Required environment:
#   ZZE_ENGINE         evo | zhongzhou
#   ZZE_ABI            arm64-v8a | x86_64
#   ZZE_SDK            Android SDK root (contains ndk/<version> and cmake/<version>)
#   ZZE_NDK_VERSION    NDK version installed under ZZE_SDK/ndk
#   ZZE_CMAKE_VERSION  CMake version installed under ZZE_SDK/cmake
#   ZZE_BUILD_ROOT     scratch directory owned by this script
#   ZZE_OUTPUT         path of the librime .so to produce
# Optional:
#   ZZE_MIN_SDK        Android API level (default 23)
#   ZZE_BOOST_DIR      directory holding include/boost (downloaded when missing)
#   ZZE_REPOSITORY_*   clone URLs, see below
set -euo pipefail

engine=${ZZE_ENGINE:?ZZE_ENGINE is required}
abi=${ZZE_ABI:?ZZE_ABI is required}
sdk=${ZZE_SDK:?ZZE_SDK is required}
ndk_version=${ZZE_NDK_VERSION:?ZZE_NDK_VERSION is required}
cmake_version=${ZZE_CMAKE_VERSION:?ZZE_CMAKE_VERSION is required}
build_root=${ZZE_BUILD_ROOT:?ZZE_BUILD_ROOT is required}
output=${ZZE_OUTPUT:?ZZE_OUTPUT is required}
min_sdk=${ZZE_MIN_SDK:-23}
jobs=${CMAKE_BUILD_PARALLEL_LEVEL:-2}
boost_dir=${ZZE_BOOST_DIR:-$build_root/boost}

librime_repo_evo=${ZZE_REPOSITORY_LIBRIME_EVO:-https://github.com/amzxyz/librime-evo.git}
lua_repo_evo=${ZZE_REPOSITORY_LUA_EVO:-https://github.com/amzxyz/librime-evo-lua.git}
octagram_repo_evo=${ZZE_REPOSITORY_OCTAGRAM_EVO:-https://github.com/amzxyz/librime-evo-octagram.git}
librime_repo_zz=${ZZE_REPOSITORY_LIBRIME_ZHONGZHOU:-https://github.com/SandyYuR/librime.git}
lua_repo_zz=${ZZE_REPOSITORY_LUA_ZHONGZHOU:-https://github.com/hchunhui/librime-lua.git}
octagram_repo_zz=${ZZE_REPOSITORY_OCTAGRAM_ZHONGZHOU:-https://github.com/lotem/librime-octagram.git}
predict_repo_zz=${ZZE_REPOSITORY_PREDICT_ZHONGZHOU:-https://github.com/fxliang/librime-predict-leveldb.git}
leveldb_repo=${ZZE_REPOSITORY_LEVELDB:-https://github.com/google/leveldb.git}
marisa_repo=${ZZE_REPOSITORY_MARISA:-https://github.com/s-yata/marisa-trie.git}
yamlcpp_repo=${ZZE_REPOSITORY_YAMLCPP:-https://github.com/jbeder/yaml-cpp.git}
opencc_repo=${ZZE_REPOSITORY_OPENCC:-https://github.com/BYVoid/OpenCC.git}

boost_archive=boost-1.92.0-cmake.tar.xz
boost_url=${ZZE_BOOST_URL:-https://github.com/boostorg/boost/releases/download/boost-1.92.0/boost-1.92.0-cmake.tar.xz}
boost_sha=${ZZE_BOOST_SHA256:-9bed76128d4e46755dbe818487788c6fceb6f72b378f4daa49b7e1e600d9088d}

case "$engine" in
  evo|zhongzhou) soname=${ZZE_SONAME:-librime.so} ;;
  *) echo "Unknown engine: $engine (expected evo or zhongzhou)." >&2; exit 2 ;;
esac
case "$soname" in
  *.so) ;;
  *) echo "Unsupported SONAME: $soname" >&2; exit 2 ;;
esac

case "$abi" in
  arm64-v8a) target=aarch64-linux-android ;;
  x86_64) target=x86_64-linux-android ;;
  *) echo "Unsupported ABI: $abi (expected arm64-v8a or x86_64)." >&2; exit 2 ;;
esac

cmake="$sdk/cmake/$cmake_version/bin/cmake"
ninja="$sdk/cmake/$cmake_version/bin/ninja"
toolchain="$sdk/ndk/$ndk_version/build/cmake/android.toolchain.cmake"
prebuilt=
for candidate in "$sdk"/ndk/"$ndk_version"/toolchains/llvm/prebuilt/*; do
  if [ -x "$candidate/bin/clang++" ]; then
    prebuilt=$candidate
    break
  fi
done
clangxx="$prebuilt/bin/clang++"

# LuaJIT strips its target objects with "$(CROSS)strip", which on a cross build
# resolves to the host strip. Put the NDK llvm-strip first so target files are
# never stripped by a host tool that may not understand them.
mkdir -p "$build_root/shim"
ln -sf "$prebuilt/bin/llvm-strip" "$build_root/shim/strip"
export PATH="$build_root/shim:$PATH"

[ -x "$cmake" ] || { echo "Missing $cmake. Install CMake $cmake_version in $sdk." >&2; exit 1; }
[ -x "$clangxx" ] || { echo "Missing $clangxx. Install NDK $ndk_version in $sdk." >&2; exit 1; }
[ -f "$toolchain" ] || { echo "Missing NDK toolchain at $toolchain." >&2; exit 1; }
if [ ! -x "$ninja" ]; then
  ninja=$(command -v ninja || true)
  [ -n "$ninja" ] || { echo "Ninja is required to build the engine." >&2; exit 1; }
fi

prefix="$build_root/$abi/prefix"
src="$build_root/src-$engine"
mkdir -p "$prefix" "$build_root"

fetch() { # fetch <directory> <url> [branch]
  local dir=$1 url=$2 branch=${3:-}
  if [ -n "${ZZE_SKIP_FETCH:-}" ] && [ -d "$dir/.git" ]; then
    git -C "$dir" rev-parse HEAD
    return
  fi
  if [ -d "$dir/.git" ]; then
    git -C "$dir" fetch --no-tags --depth 1 origin ${branch:+"$branch"}
    git -C "$dir" checkout --detach FETCH_HEAD
  else
    rm -rf "$dir"
    mkdir -p "$(dirname "$dir")"
    if [ -n "$branch" ]; then
      git clone --no-tags --depth 1 --branch "$branch" "$url" "$dir"
    else
      git clone --no-tags --depth 1 "$url" "$dir"
    fi
  fi
  git -C "$dir" rev-parse HEAD
}

download() { # download <url> <destination>
  local url=$1 destination=$2
  local attempt=1
  while [ "$attempt" -le 4 ]; do
    if command -v curl > /dev/null 2>&1; then
      curl --fail --location --retry 2 --silent --show-error --output "$destination" "$url" && return 0
    elif command -v wget > /dev/null 2>&1; then
      wget --quiet --tries=2 --output-document="$destination" "$url" && return 0
    else
      python3 - "$url" "$destination" <<'PY' && return 0
import shutil, sys, urllib.request
with urllib.request.urlopen(sys.argv[1], timeout=120) as response, open(sys.argv[2], "wb") as output:
    shutil.copyfileobj(response, output)
PY
    fi
    echo "Download failed (attempt $attempt): $url" >&2
    rm -f "$destination"
    attempt=$((attempt + 1))
    sleep $((2 ** attempt))
  done
  return 1
}

prepare_boost() {
  local marker="$boost_dir/include/boost/version.hpp"
  [ -f "$marker" ] && return
  echo "Downloading Boost headers from $boost_url"
  local archive="$build_root/$boost_archive"
  local extract="$build_root/boost-src"
  if [ ! -f "$archive" ]; then
    download "$boost_url" "$archive"
  fi
  printf '%s  %s\n' "$boost_sha" "$archive" | sha256sum --check --status - || {
    echo "Boost archive checksum mismatch." >&2
    exit 1
  }
  rm -rf "$extract"
  mkdir -p "$extract"
  tar -xJf "$archive" --strip-components=1 --directory "$extract" || {
    echo "tar could not unpack the Boost archive; retrying with Python." >&2
    python3 - "$archive" "$extract" <<'PY'
import sys, tarfile
archive, destination = sys.argv[1], sys.argv[2]
with tarfile.open(archive, mode="r:xz") as bundle:
    for member in bundle.getmembers():
        parts = member.name.split("/", 1)
        if len(parts) != 2 or not parts[1]:
            continue
        member.name = parts[1]
        bundle.extract(member, destination, filter="data")
PY
  }
  mkdir -p "$boost_dir/include/boost"
  local dir
  for dir in "$extract"/libs/*/include/boost; do
    [ -d "$dir" ] || continue
    cp -a "$dir/." "$boost_dir/include/boost/"
  done
  [ -f "$marker" ] || { echo "Boost headers were not assembled correctly." >&2; exit 1; }
  # Keep the license next to the cached headers so later jobs can still ship it.
  [ -f "$extract/LICENSE_1_0.txt" ] && cp "$extract/LICENSE_1_0.txt" "$boost_dir/LICENSE_1_0.txt"
  return 0
}

prepare_evo() {
  fetch "$src/librime" "$librime_repo_evo"
  fetch "$src/librime/plugins/lua" "$lua_repo_evo"
  git -C "$src/librime/plugins/lua" submodule update --init --recursive --depth 1
  [ -f "$src/librime/plugins/lua/thirdparty/luajit/src/lua.h" ] || {
    echo "The Evo Lua plugin is missing its LuaJIT submodule." >&2
    exit 1
  }
  fetch "$src/librime/plugins/evo-octagram" "$octagram_repo_evo"
}

prepare_zhongzhou() {
  fetch "$src/librime" "$librime_repo_zz" zhongzhou
  fetch "$src/librime/plugins/octagram" "$octagram_repo_zz"
  fetch "$src/librime/plugins/predict" "$predict_repo_zz"
  fetch "$src/librime/plugins/lua" "$lua_repo_zz"
  if [ -z "${ZZE_SKIP_FETCH:-}" ] || [ ! -d "$src/lua-thirdparty/lua5.4" ]; then
    rm -rf "$src/lua-thirdparty"
    fetch "$src/lua-thirdparty" "$lua_repo_zz" thirdparty
  fi
  rm -rf "$src/librime/plugins/lua/thirdparty"
  mkdir -p "$src/librime/plugins/lua/thirdparty"
  local dir
  for dir in "$src/lua-thirdparty"/lua5.*; do
    [ -d "$dir" ] && cp -a "$dir" "$src/librime/plugins/lua/thirdparty/"
  done
  [ -f "$src/librime/plugins/lua/thirdparty/lua5.4/lua.h" ] || {
    echo "The librime-lua thirdparty branch did not provide lua5.4 headers." >&2
    exit 1
  }
}

prepare_dependencies() {
  fetch "$src/deps/leveldb" "$leveldb_repo"
  fetch "$src/deps/marisa-trie" "$marisa_repo"
  fetch "$src/deps/yaml-cpp" "$yamlcpp_repo"
  if [ "$engine" = zhongzhou ]; then
    fetch "$src/deps/opencc" "$opencc_repo"
  fi
}

cflags="--target=$target$min_sdk --sysroot=$prebuilt/sysroot -ffile-prefix-map=$build_root=. -Os"
cxxflags="$cflags -DBOOST_ALL_NO_EMBEDDED_GDB_SCRIPTS"

toolchain_args=(
  -G Ninja
  -DCMAKE_MAKE_PROGRAM="$ninja"
  -DCMAKE_TOOLCHAIN_FILE="$toolchain"
  -DANDROID_ABI="$abi"
  -DANDROID_PLATFORM="android-$min_sdk"
  -DANDROID_STL=c++_static
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
  -DCMAKE_INSTALL_PREFIX="$prefix"
  -DCMAKE_INSTALL_LIBDIR=lib
  -DCMAKE_C_FLAGS="$cflags"
  -DCMAKE_CXX_FLAGS="$cxxflags"
  -DBUILD_SHARED_LIBS=OFF
  -DBUILD_TESTING=OFF
)

build_dependency() { # build_dependency <name> <source> [extra cmake flags...]
  local name=$1 source=$2
  shift 2
  echo "== Building $name" >&2
  "$cmake" -S "$source" -B "$build_root/$abi/$name" "${toolchain_args[@]}" "$@"
  "$cmake" --build "$build_root/$abi/$name" --target install --parallel "$jobs"
}

prepare_boost
case "$engine" in
  evo) prepare_evo ;;
  zhongzhou) prepare_zhongzhou ;;
esac
prepare_dependencies

build_dependency leveldb "$src/deps/leveldb" \
  -DLEVELDB_BUILD_TESTS=OFF -DLEVELDB_BUILD_BENCHMARKS=OFF -DLEVELDB_INSTALL=ON
build_dependency marisa "$src/deps/marisa-trie" -DENABLE_TOOLS=OFF
build_dependency yaml-cpp "$src/deps/yaml-cpp" \
  -DYAML_CPP_BUILD_TESTS=OFF -DYAML_CPP_BUILD_TOOLS=OFF -DYAML_CPP_BUILD_CONTRIB=OFF \
  -DYAML_CPP_INSTALL=ON
if [ "$engine" = zhongzhou ]; then
  build_dependency opencc "$src/deps/opencc" \
    -DUSE_SYSTEM_MARISA=ON -DCMAKE_LIBRARY_PATH="$prefix/lib" \
    -DCMAKE_PREFIX_PATH="$prefix" \
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH \
    -DCMAKE_CXX_FLAGS="$cxxflags -I$prefix/include" \
    -DBUILD_DOCUMENTATION=OFF -DBUILD_PYTHON=OFF -DBUILD_OPENCC_JIEBA_PLUGIN=OFF \
    -DENABLE_GTEST=OFF -DENABLE_BENCHMARK=OFF -DOPENCC_BUILD_TOOLS=OFF \
    -DOPENCC_BUILD_DATA=OFF -DOPENCC_ENABLE_INSTALL=ON \
    -DUSE_SYSTEM_PYBIND11=OFF -DUSE_SYSTEM_RAPIDJSON=OFF -DUSE_SYSTEM_TCLAP=OFF
fi

case "$engine" in
  evo) plugins="lua evo-octagram" ;;
  zhongzhou) plugins="lua octagram predict" ;;
esac

dependency_paths=(
  -DLevelDb_INCLUDE_PATH="$prefix/include" -DLevelDb_LIBRARY="$prefix/lib/libleveldb.a"
  -DMarisa_INCLUDE_PATH="$prefix/include" -DMarisa_LIBRARY="$prefix/lib/libmarisa.a"
  -DYamlCpp_INCLUDE_PATH="$prefix/include" -DYamlCpp_NEW_API="$prefix/include"
  -DYamlCpp_LIBRARY="$prefix/lib/libyaml-cpp.a"
)
if [ "$engine" = zhongzhou ]; then
  dependency_paths+=(
    -DOpencc_INCLUDE_PATH="$prefix/include" -DOpencc_LIBRARY="$prefix/lib/libopencc.a"
  )
fi

echo "== Building librime ($engine, plugins: $plugins)" >&2
RIME_PLUGINS="$plugins" "$cmake" -S "$src/librime" -B "$build_root/$abi/librime" \
  "${toolchain_args[@]}" \
  -DBUILD_STATIC=ON -DBUILD_SEPARATE_LIBS=OFF -DBUILD_MERGED_PLUGINS=ON \
  -DBUILD_TEST=OFF -DBUILD_TOOLS=OFF -DBUILD_SAMPLE=OFF -DBUILD_DATA=OFF \
  -DALSO_LOG_TO_STDERR=ON \
  -DBoost_ROOT="$boost_dir" -DBoost_INCLUDE_DIR="$boost_dir/include" \
  -DBoost_NO_BOOST_CMAKE=ON -DBoost_NO_SYSTEM_PATHS=ON \
  "${dependency_paths[@]}"
RIME_PLUGINS="$plugins" "$cmake" --build "$build_root/$abi/librime" --target rime-static --parallel "$jobs"

archive="$build_root/$abi/librime/lib/librime.a"
[ -f "$archive" ] || { echo "librime.a was not produced at $archive." >&2; exit 1; }

deps=("$prefix/lib/libleveldb.a" "$prefix/lib/libmarisa.a" "$prefix/lib/libyaml-cpp.a")
if [ "$engine" = zhongzhou ]; then
  deps+=("$prefix/lib/libopencc.a")
fi
for dep in "${deps[@]}"; do
  [ -f "$dep" ] || { echo "Missing dependency archive: $dep" >&2; exit 1; }
done

map="$build_root/engine-exports.map"
printf '%s\n' "RIME_ENGINE_1 {" "  global: rime_get_api;" "  local: *;" "};" > "$map"

mkdir -p "$(dirname "$output")"
"$clangxx" --target="$target$min_sdk" --sysroot="$prebuilt/sysroot" \
  -shared -fPIC -static-libstdc++ -Wl,--no-undefined \
  -Wl,--whole-archive "$archive" -Wl,--no-whole-archive "${deps[@]}" \
  -Wl,--version-script="$map" -Wl,-soname,"$soname" \
  -Wl,-z,max-page-size=16384 -Wl,-z,relro,-z,now,-z,noexecstack \
  -Wl,--build-id=sha1 -llog -landroid \
  -o "$output"
"$prebuilt/bin/llvm-strip" --strip-unneeded "$output"

"$prebuilt/bin/llvm-readelf" -dW "$output" | grep -F "Library soname: [$soname]" > /dev/null || {
  echo "Expected SONAME $soname in $output." >&2
  exit 1
}
symbols=$("$prebuilt/bin/llvm-nm" -D --defined-only "$output" | awk '{print $3}' | sed 's/@.*//')
echo "Exports: $(echo "$symbols" | tr '\n' ' ')"
printf '%s\n' "$symbols" | grep -qx rime_get_api || {
  echo "rime_get_api is not exported by $output." >&2
  exit 1
}
echo "Built $output"
