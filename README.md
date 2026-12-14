# Librime Evo 与 Zhongzhou 引擎

基于 [梁佬的 Rime 插件模板](https://github.com/fxliang/rime-plugin-template) 改写，
适用于支持外置 Rime 引擎的前端，例如 [Foxy](https://github.com/fxliang/foxy) 与
[中州鹅](https://github.com/SandyYuR/Zhongzhou-Goose)。

一次工作流运行同时产出：

- **两个引擎各自的插件 APK**：装到前端即可在前端的引擎设置里选择 **Librime Evo** 或 **Librime Zhongzhou**。
- **两个可独立加载的引擎 `.so`**：[amzxyz/librime-evo](https://github.com/amzxyz/librime-evo) 与
  [SandyYuR/librime](https://github.com/SandyYuR/librime/tree/zhongzhou)（`zhongzhou` 分支），可放进前端的外置引擎目录。
- **一份 GitHub Release**：每种引擎和架构各一个 APK 与一个 `.so`，共 8 个附件。

方案、词库、`.dlm` 与 `.gram` 模型都由前端的 Rime 数据目录提供，产物里不含这些数据。

## 发布

进入 [Actions](https://github.com/SandyYuR/rime-plugin-template/actions/workflows/release.yml)，
选择 **Run workflow**。工作流按运行创建时的北京时间和运行编号生成版本，
例如标签 `v2026.12.13.1` 对应 `librime-evo-v2026.12.13.1-arm64-v8a.apk`。

三个阶段：

| 阶段 | 内容 |
| --- | --- |
| `prepare` | 校验签名密钥，生成 `YYYY.MM.DD.<运行编号>` 版本号并查重 |
| `build` | 2 个引擎 × 2 种架构并行构建 `.so`，打包并复核 `SHA256SUMS`，再用同一个 `.so` 产出、签名并验证插件 APK |
| `release` | 汇总 4 个 APK 与 4 个 `.so`，发一个 GitHub Release |

### 一次运行的完整流程

1. **`prepare`**：检查 `SIGNING_KEY`、`KEY_STORE_PASSWORD`、`ALIAS`、`KEY_PASSWORD` 四个 Secret；
   按运行创建时的北京时间加运行编号得到 `vYYYY.MM.DD.<运行编号>`，同名 Release 已存在就报错退出。
2. **`build`**：evo / zhongzhou × arm64-v8a / x86_64 共 4 个任务并行，每个任务依次：
   1. 检出本仓库触发运行的提交（仓库本身没有子模块），安装该引擎对应的 NDK、CMake 3.31.6、
      build-tools 36.0.0 和 platform 36；
   2. [lib/build-engine.sh](lib/build-engine.sh) 拉取上游源码，编译依赖与 librime，链接成只导出
      `rime_get_api` 的 `librime.so`，并检查 SONAME 与导出符号；
   3. [lib/pack-engine.sh](lib/pack-engine.sh) 产出引擎目录（`.so`、`engine-manifest.json`、许可证、
      `SHA256SUMS`），复核校验和后上传 Actions Artifact `engine-<引擎>-<架构>`；
   4. Gradle 用刚编好的 `.so` 产出插件 APK，zipalign、apksigner 签名，再由
      [lib/verify-apk.py](lib/verify-apk.py) 校验包名、版本、ABI 和 `lib/<abi>/librime.so`，
      上传 `apk-<引擎>-<架构>`。
3. **`release`**：下载全部 Artifact，汇总 4 个 APK 与 4 个 `.so`，用
   [lib/release-notes.py](lib/release-notes.py) 生成说明（引擎、组件名与提交都链接到对应的上游仓库
   和提交页），创建标签为 `v<版本>` 的 GitHub Release。

仓库 Actions Secrets 使用 `SIGNING_KEY`（keystore 的 Base64）、`KEY_STORE_PASSWORD`、
`ALIAS` 和 `KEY_PASSWORD`。用同一把密钥签署后续版本可支持覆盖安装。
`KEY_STORE_PASSWORD` 用于打开 keystore，`KEY_PASSWORD` 用于解锁别名对应的私钥。

## 每次运行都取上游最新

仓库不再锁定子模块，也没有 `sources.lock.json`：`.gitmodules` 和 `lib/` 下的子模块指针都已删除。
四个构建任务每次运行都对上游做 `git clone --no-tags --depth 1`，取的是默认分支（或指定分支）
的最新提交，不带标签也不带历史。

**Librime Evo** 拉取：

- [amzxyz/librime-evo](https://github.com/amzxyz/librime-evo) `main`：librime 本体
- [amzxyz/librime-evo-lua](https://github.com/amzxyz/librime-evo-lua) `main`：lua 插件，含 [LuaJIT](https://github.com/LuaJIT/LuaJIT) 子模块
- [amzxyz/librime-evo-octagram](https://github.com/amzxyz/librime-evo-octagram) `main`：octagram 插件
- 依赖：[google/leveldb](https://github.com/google/leveldb)、[s-yata/marisa-trie](https://github.com/s-yata/marisa-trie)、[jbeder/yaml-cpp](https://github.com/jbeder/yaml-cpp)

**Zhongzhou** 拉取：

- [SandyYuR/librime](https://github.com/SandyYuR/librime/tree/zhongzhou) 的 `zhongzhou` 分支：librime 本体
- [hchunhui/librime-lua](https://github.com/hchunhui/librime-lua) 的默认分支（`master`）与 `thirdparty` 分支：lua 插件（in-tree Lua 5.4）
- [lotem/librime-octagram](https://github.com/lotem/librime-octagram)：octagram 插件
- [fxliang/librime-predict-leveldb](https://github.com/fxliang/librime-predict-leveldb)：predict 插件
- 依赖：[google/leveldb](https://github.com/google/leveldb)、[s-yata/marisa-trie](https://github.com/s-yata/marisa-trie)、[jbeder/yaml-cpp](https://github.com/jbeder/yaml-cpp)、[BYVoid/OpenCC](https://github.com/BYVoid/OpenCC)

上游任一仓库更新后，直接再运行一次工作流即可得到新产物，产物文件名里的提交短码会随之变化。
下面这些不在“每次取最新”的范围内：

1. **LuaJIT**：它是 [amzxyz/librime-evo-lua](https://github.com/amzxyz/librime-evo-lua) 的子模块（指向
   [LuaJIT/LuaJIT](https://github.com/LuaJIT/LuaJIT) 的 `v2.1` 分支），按该仓库最新提交里记录的指针检出，
   不是 LuaJIT 上游自己的最新提交。
2. **Boost**：固定用 [boostorg/boost](https://github.com/boostorg/boost/releases/tag/boost-1.92.0) 1.92.0
   源码包并校验 SHA-256（`build-engine.sh` 的 `ZZE_BOOST_URL` / `ZZE_BOOST_SHA256`），两个引擎共用一份。
3. **工具链**：NDK 版本（Evo `28.2.13676358`、Zhongzhou `28.0.13004108`）写在 `release.yml` 的
   `build` 矩阵里，CMake、build-tools、platform 写在 `env` 里，Gradle 与 AGP 版本由仓库内的
   wrapper 和构建脚本决定。

上游若改了 CMake 接口，构建会明确失败而不是静默产出错误产物。

## 两种引擎的差异

| | Librime Evo | Zhongzhou |
| --- | --- | --- |
| 源码 | [amzxyz/librime-evo](https://github.com/amzxyz/librime-evo) | [SandyYuR/librime](https://github.com/SandyYuR/librime/tree/zhongzhou) 的 `zhongzhou` 分支 |
| 插件 | [lua](https://github.com/amzxyz/librime-evo-lua)（LuaJIT）、[evo-octagram](https://github.com/amzxyz/librime-evo-octagram) | [lua](https://github.com/hchunhui/librime-lua)（in-tree Lua 5.4）、[octagram](https://github.com/lotem/librime-octagram)（lotem）、[predict](https://github.com/fxliang/librime-predict-leveldb) |
| 额外依赖 | 无 | [OpenCC](https://github.com/BYVoid/OpenCC) |
| 模型格式 | `.dlm` | `.gram` |
| 插件 APK | `org.rime.plugin.evo`，插件 ID `librime-evo` | `org.rime.plugin.zhongzhou`，插件 ID `librime-zhongzhou` |

两套 octagram 插件不同源，模型不可互换。两个 `.so` 的 SONAME 都是 `librime.so`，
只导出 `rime_get_api` 一个符号。两个 APK 的包名不同，可以同时安装。

## 引擎 `.so` 产物结构

两个引擎输出同一套目录结构：

```text
librime-<提交前8位>-<abi>.so   引擎本体，SONAME 为 librime.so，仅导出 rime_get_api
engine-manifest.json          提交、版本、ABI、NDK/CMake、SO 摘要与加载对齐
licenses/<组件>/...            引擎与随附依赖的许可证原文
SHA256SUMS                    上面全部文件的校验和
```

清单里的组件名与上游仓库对应：Evo 的 lua 插件记为 `librime-evo-lua`，Zhongzhou 的记为 `librime-lua`。
每个任务结束前用 `sha256sum -c SHA256SUMS` 复核，再以 `engine-<引擎>-<架构>` 为名
上传到 Actions Artifacts（保留 90 天）。Release 附件只有 APK 与 `.so`，不含 `.tar.gz`。

## 本地构建

需要 JDK 21（APK）、Android SDK 36、CMake 3.31.6、至少一个 NDK，
以及 Bash、GNU Make、git、tar、xz 和 curl（或 wget）。

```sh
git clone https://github.com/SandyYuR/rime-plugin-template.git
cd rime-plugin-template

# 只出引擎 .so
ZZE_ENGINE=zhongzhou ZZE_ABI=arm64-v8a \
ZZE_SDK=$ANDROID_HOME ZZE_NDK_VERSION=28.0.13004108 \
ZZE_CMAKE_VERSION=3.31.6 ZZE_BUILD_ROOT=$PWD/.cxx/zz \
ZZE_OUTPUT=$PWD/out/librime.so bash lib/build-engine.sh

# 打包成可发布的目录
ZZE_ENGINE=zhongzhou ZZE_ABI=arm64-v8a ZZE_BUILD_ROOT=$PWD/.cxx/zz \
ZZE_LIBRARY=$PWD/out/librime.so ZZE_PACKAGE=$PWD/out/pkg \
ZZE_NDK_VERSION=28.0.13004108 ZZE_CMAKE_VERSION=3.31.6 bash lib/pack-engine.sh

# 出 APK（默认 evo + arm64-v8a）
./gradlew :app:assembleRelease
./gradlew :app:assembleRelease -PpluginEngine=zhongzhou -PpluginAbi=x86_64
```

`build-engine.sh` 支持 `ZZE_SKIP_FETCH=1` 复用已克隆的源码树，便于反复调试。
仅支持 `arm64-v8a` 与 `x86_64` 两种 ABI，每次构建只生成所选架构的产物。
本地签名可按 `keystore.properties.example` 配置。运行 `./gradlew :app:rimeClean` 可清理原生编译缓存。
