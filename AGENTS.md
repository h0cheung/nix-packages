# AGENTS.md — `nix-packages` 打包原则、架构与工程规范

本仓库（`h0cheung/nix-packages`）是面向多平台（`x86_64-linux`、`aarch64-linux`、`aarch64-darwin`）的个人 Nix Flake 软件包与私有二进制缓存（`https://nix.h0cheung.de`）发布仓库，作为下游 `nixos-config` 的统一包来源与版本锚点。

本文档是本仓库面向所有开发者与 AI Agent 的**规范唯一事实来源（SSOT）**。

---

## 1. 目录结构规范

新增或重构包时，必须合理拆分目录边界，保持结构清晰、职责单一：

```text
.
├── flake.nix                         # Flake 入口：inputs 锁定、按平台暴露 packages / nixosModules
├── flake.lock                        # Flake 输入锁文件（CI 验证全绿后自动更新）
├── pkgs/                             # 软件包定义区（按复杂度与上游域合理拆分）
│   ├── <simple-pkg>.nix              # ① 单文件包：无独立 sources.json/补丁/辅助脚本时直接放单文件（如 macsimize6.nix）
│   ├── <pkg>/                        # ② 独立多文件包：带 sources.json、patches/、module.nix 或辅助脚本时建独立目录
│   │   ├── default.nix               #    包构建入口（推荐 pkgs.callPackage 风格）
│   │   ├── sources.json              #    上游版本、URL、rev 与 SRI hash 锁清单
│   │   └── patches/                  #    本地维护的有序补丁（0001-*.patch）
│   ├── <upstream-domain>/            # ③ 同源多包组：共享同一上游 monorepo 或硬件子系统时归组
│   │   │                             #    如 armada-freedom/、qcom-mobile/、phonewave/、droidloom/、kait2en/
│   └── <device>/                     # ④ 单机型专属资产：仅放真正不可复用的单机型固件/配置（如 tb322fc/）
├── scripts/
│   ├── ci-build-and-push.sh          # 零流量 HEAD 缓存短路构建与推送入口（自动展开 .doc/.man/.info）
│   ├── push-nix-cache.sh             # 上游缓存去重、签名、16 MiB 分片上传与代际 GC slot 提交
│   ├── compute-slice-hashes.py       # 多包共享 monorepo 的分片稀疏检出 SRI hash 计算器
│   └── update-<pkg>.sh               # 各上游包的自动同步脚本
├── .github/
│   ├── workflows/                    # 按职责与资源预算拆分的 GitHub Actions
│   ├── copilot-instructions.md       # GitHub Copilot 编码与评审约束（指向本文档）
│   └── PULL_REQUEST_TEMPLATE.md      # PR 强制自检清单
├── AGENTS.md                         # 本规范文档（SSOT）
├── CLAUDE.md                         # Claude Code 入口指针（引用 AGENTS.md）
└── .editorconfig                     # 统一缩进、换行与编码约定
```

### 目录与命名硬规则
- **禁止无关包混杂**：不同上游、不同生命周期的包不得塞进同一目录；单包一旦产生 `sources.json`、补丁或额外脚本，应拆成 `pkgs/<name>/` 目录。
- **区分通用组件与单机型资产**：
  - 可跨机型复用的包、补丁与脚本使用上游或平台后缀（如 `*-armadaos-freedom`、`*-qcom-mobile`），**禁止在通用包名、脚本或路径中硬编码具体机型代号**（如 `tb322fc`）。
  - 只有确实绑定单台硬件的固件、音频 UCM、热控配置等才归入 `pkgs/<device>/` 并带机型前缀。
- **Flake Git 追踪铁律**：Nix Flake 仅可见 Git 已追踪文件；新建文件后必须先 `git add`（或 `git add -N`）再执行 `nix eval` / `nix build`。

---

## 2. 核心打包原则（高优先级约束）

### 2.1 禁止缓存命中时拉取上游源码、Release 或大文件（零 IFD 原则）
> **原则**：当消费端主机（如 `nixos-config` 的 `nh os switch`）或 CI 命中私有/上游二进制缓存时，评估期（`nix eval`）应尽量做到 **0 字节下载上游源码、Release 归档或大体积 monorepo**。

- **严禁评估期 IFD（Import From Derivation）**：
  - 禁止对 `fetchFromGitHub`、`fetchgit`、`fetchurl`、`runCommand` 等 derivation 输出调用 `builtins.path`、`builtins.readDir`、`builtins.readFile`、`builtins.pathExists` 或 `import`（唯一例外需有充分理由且目标体积在极小 KB 级，如 `armada-kernel-config` 的稀疏切片，并应持续评估是否可静态化至 `sources.json`）。
  - **补丁列表禁止用 `builtins.readDir` 扫描外部 derivation**：改在 `postPatch` 中通过 `LC_ALL=C` 有序 shell 循环遍历 `"${patchDir}"/*.patch` 应用。
  - **板级探测/特性开关禁止用 `builtins.pathExists` 探测外部源码**：由同步脚本写入 `sources.json` 字段，评估期直接读本地 JSON。
- **优先使用 FOD（Fixed-Output Derivation）+ SRI 哈希**：所有外部下载统一使用 `hash = "sha256-..."`（SRI 格式），禁止使用旧版 `sha256` base32、无哈希 fetch 或在构建期偷偷联网。

### 2.2 避免单次 Commit 触发全仓不必要的重打包（变更隔离原则）
> **原则**：一个多包仓库中，某一个包或上游 monorepo 某一个目录的提交，绝对不能波及无关包的 `drvPath` / `outPath`。

- **共享 Monorepo 必须做内容寻址分片锁定**：
  - 多个包共享同一上游大仓库（如 `armadaos-freedom`、`armada`）时，不得让所有包直接依赖整仓 `rev` 或全局日期作为版本号。
  - 必须在 `sources.json` 中为每个子切片独立记录 `source`、`rev`、`paths`、`hash`，通过 `pkgs.fetchgit { sparseCheckout = slice.paths; nonConeMode = true; fetchSubmodules = false; hash = slice.hash; }` 独立拉取。
  - 同步脚本只在某切片的 NAR 哈希**实际变化**时才更新该切片的 `rev` 与 `hash`；未变动的切片保留原 `rev` 与 `hash`，保证下游包 `drvPath` 字节级不变。
  - 从分片派生版本号时（如 `sliceRev`），基于固定输出路径自身的哈希前缀生成（`toString` 不触发 realization），禁止使用整仓 commit 或运行日期。
- **不污染共享基座与反向依赖闭包**：
  - 避免通过全局 `overlay` 替换 `pkgs.pipewire`、`pkgs.alsa-ucm-conf` 等底层公共库（会导致整个反向依赖链脱离 `cache.nixos.org`）；改用独立包名并在下游 NixOS 模块中通过 `services.*.package` 或运行时环境变量注入。
- **编译器缓存不得导致 `outPath` 分叉**：
  - 为内核、Mesa 等重型包启用 `ccache` / `ld.lld --thinlto-cache-dir` 时，必须在 wrapper 内动态检测沙箱挂载目录（如 `/var/cache/ccache`、`[ -w ... ]`）；未挂载时自动退回 `CCACHE_DISABLE=1`，确保 CI 与实机消费端算出的 `outPath` 100% 一致，且运行时闭包不含缓存工具污染。

### 2.3 源码构建 vs 二进制解包路线
- **优先上游原生方案**：优先基于上游源码规范构建或直接复用上游预构建二进制缓存（如 `cache.nixos.org`、`cache.lantian.pub/lantian`）。
- **第三方二进制重打包首选 Debian (`.deb`)**：
  - 当上游同时提供 `.deb` 与 Arch (`.pkg.tar.zst`) 时，**优先解包 `.deb`**，避免 Arch 的 glibc / 基础库 ABI 新于 NixOS 造成运行时不兼容。
  - 使用 `stdenvNoCC.mkDerivation` + `dpkg`（`dpkg-deb -x`）+ `autoPatchelfHook`（配 `dontStrip = true`）。
  - 保留应用原生目录布局（如 `$out/opt/<app-id>/`），确保依赖 `current_exe()` 的程序能正常定位 `resources/`、`skills/` 与同级 CLI；在 `postFixup`（`autoPatchelf` 之后）再执行 `wrapProgram`。
  - 必须补齐运行期隐式依赖：
    - `dlopen` 加载的库（如 `libpulseaudio`、`vulkan-loader`、`libglvnd`、`wayland`）写入 `appendRunpaths`；
    - GTK4 / WebKitGTK / GUI 应用补齐 `wrapGAppsHook4`、`glib-networking`、`gst_all_1.*`、**`adwaita-icon-theme`、`hicolor-icon-theme`、`shared-mime-info`**（并在 `XDG_DATA_DIRS` 中显式注入，避免在非 GNOME 桌面下出现 `image-missing-symbolic` 损坏图标）；
    - 改写 `.desktop`、systemd unit、D-Bus service 与辅助脚本中的 `/usr/bin`、`/usr/lib`、`/opt/...` 硬编码路径。

### 2.4 社区通用 Nixpkgs 打包规范
结合 Nixpkgs 官方指南与社区最佳实践，所有包应遵守以下规范：

- **代码格式（RFC 166 / `nixfmt`）**：
  - 遵循 RFC 166 风格（2 空格缩进、LF 换行、UTF-8、尾逗号/对齐交由 `nixfmt` 处理）；详见 `.editorconfig`。
- **完整的 `meta` 元数据**（修改 `meta` 不影响构建哈希）：
  - `description`：简短清晰的单行英文说明（末尾不加句号）；
  - `homepage`：上游主页或仓库 URL；
  - `license`：使用标准 `lib.licenses.*`；
  - `platforms`：精确声明支持的系统列表（如 `[ "x86_64-linux" "aarch64-linux" ]`），避免不支持的架构误求值；
  - `mainProgram`：凡包含主可执行文件的 CLI/GUI 包必须声明，便于消费端使用 `lib.getExe`；
  - `sourceProvenance`：二进制解包必须显式声明 `with lib.sourceTypes; [ binaryNativeCode ]`。
- **规范的依赖分层**：
  - 构建期工具（`pkg-config`、`cmake`、`dpkg`、`autoPatchelfHook`、`makeWrapper`、`wrapGAppsHook4` 等）只放 `nativeBuildInputs`；
  - 目标平台链接库与运行时数据放 `buildInputs`；
  - 绝不将私钥、Token、临时文件或多余构建产物打入 `$out`。
- **强制轻量安装自检（`doInstallCheck = true`）**：
  - 在 `installCheckPhase` 中检查核心可执行文件与资源存在、确认 `.desktop`/systemd/D-Bus 文件无未改写的 `/usr/bin/` 或 `/opt/` 硬编码残留，并尽可能执行无副作用的 `--help` / `--version` 冒烟测试。
  - 若有独立集成验证，可挂在 `passthru.tests` 下。
- **多输出缓存友好**：
  - `scripts/ci-build-and-push.sh` 会自动检查不含 `.` 的裸包属性的 `.outputs`，一并缓存 `doc`、`man`、`info` 输出，确保消费端 NixOS 保持 `documentation.doc.enable = true` 而不触发本地重编；
  - 需要额外非默认输出（如内核的 `.modules`、`.dev`）时，在 workflow 中显式作为参数传给 `ci-build-and-push.sh`。
- **禁止破坏可复现性**：
  - 严禁依赖网络时间、宿主机路径或非确定性输出；
  - `lib.overrideAttrs` 修改上游包时注意是否会因 `depsBuildBuild` 覆盖 `PATH`（如 `mesa` 需要显式在 `preConfigure` 注入 `CC`/`CXX`/`PATH`）。

---

## 3. GitHub Actions 拆分与自动化同步规范

### 3.1 合理拆分 Workflow 与 Job
- **按职责拆分 Workflow**：
  - `.github/workflows/build-and-cache.yml`：主构建、缓存发布与日常锁文件更新；
  - `.github/workflows/update-armada-freedom.yml`：独立的上游高频/硬件栈同步流水线（独立验证通过后自动提交，构建失败则自动开 PR 供人工介入，不阻塞主构建）；
  - `.github/workflows/auto-retry.yml`：针对 GitHub runner 偶发取消/超时的有限自动重试（最多 2 次，且跳过已被新 commit 覆盖的 run）。
- **按架构、耗时、内存与缓存预算拆分 Job**：
  - 同一架构下，**普通轻量包**按域合并到一个 runner 顺序执行；**高内存/长耗时/需独立 compiler cache 的重包**（如 `paseo-bun`、`msime`、`linux-armadaos-freedom-lto`、`qcom-mobile`、`Phonewave & Droidloom`、`kait2en-kernel-modules`）必须拆为独立并发 Job，防止单个重包 OOM、撑爆磁盘或拖慢整条流水线。
  - `push` / `pull_request` 触发时设置 `should_update=false`（仅验证当前提交，不改写 `flake.lock`）；`schedule` / 手动 `workflow_dispatch` 开启 `update_inputs=true` 时才执行上游更新。
  - 所有构建 Job 统一调用 `./scripts/ci-build-and-push.sh "<slot>" "<attr>"...`：先对 `nix.h0cheung.de/<hash>.narinfo` 发轻量 `HEAD` 请求，命中则 **0 字节 NAR 出口直接跳过构建**并刷新代际保留 slot。
  - **严格门禁**：`commit-lock` / `finalize` 必须在所有关联平台构建 Job 全绿之后才允许将更新后的 `flake.lock` / `sources.json` 推回 `main`（提交信息带 `[skip ci]`）。
- **控制 GitHub Actions Cache 总预算（10 GiB 上限）**：
  - `actions/cache/restore@v4` + 条件 `actions/cache/save@v4` 仅分配给编译耗时极长的重包（当前为内核 ThinLTO + `ccache` 与 Mesa `ccache`），且总占用应控制在安全水位内；
  - 禁止直接使用无条件的 `actions/cache@v4` 保存编译缓存：当 `ci-build-and-push.sh` 命中 Nix 二进制缓存秒跳过编译时，无条件 save 要么会向 `refs/heads/main` 写入 ~200 B 空壳占坑污染后续 PR，要么会在 key 变化时重复上传数 GiB 未变化缓存；必须拆分为 `restore` + 仅当目录 ≥ 1 MiB 且本次确实产生新写入文件时才 `save`；
  - 在 `ubuntu-24.04-arm` 等 runner 上缓存 `/var/cache/*` 前，必须先执行 `sudo mkdir -p` 与 `sudo chown "$(id -u):$(id -g)"`，再运行 `actions/cache/restore@v4`，避免 tar 权限报错。
- **macOS (`aarch64-darwin`) Runner 调度特性**：
  - GitHub Actions 的 macOS ARM runner 有一定几率长时间排队分配不到机器或超时，**尤其是 UTC 12:00–22:00（北京时间 20:00–次日 06:00）高峰期**；
  - 当本次改动仅涉及 Linux 包时，可只关注并依据 Linux 相关 Job 的结果判断是否验证通过并合入，不必被无关的 `aarch64-darwin` 排队或偶发超时阻塞。

### 3.2 上游自动同步脚本规范（硬性要求）
> **原则**：**凡是有外部上游的包，如无明确特殊理由（如上游已归档、永久锁定或依赖手工补丁移植），必须配套编写 `scripts/update-<pkg>.sh` 并接入对应 workflow 的自动同步流程。**

编写自动同步脚本时必须满足以下约束：
1. **接入完整闭环**：
   - 在对应 workflow 的 `prepare` 阶段调用 `./scripts/update-<pkg>.sh`；
   - 将脚本更新的 `sources.json` / `*.hash` / `flake.nix` / `flake.lock` 加入 `upload-artifact` 快照列表；
   - 将相同文件加入 `commit-lock` 的 `git diff --quiet` 检查与 `git add` 列表。
2. **无变更快速退出**：先通过轻量 API（支持 `GITHUB_TOKEN` 鉴权）比对当前版本/commit，一致且未传 `--force` 时直接 `exit 0`，禁止盲目下载。
3. **尊重分支/PR 锁定**：若 `sources.json` 指定了非默认 `ref`（如测试上游特性 PR 分支），脚本必须读取并保留 `owner`/`repo`/`ref`，**严禁静默回退到上游默认 `main`**。
4. **原子写入**：先写同目录临时文件再 `mv` 替换，防止脚本中途失败破坏 manifest。
5. **共享 monorepo 必须按切片更新**：调用 `scripts/compute-slice-hashes.py` 仅在切片内容哈希变化时更新对应切片的 `rev` 与 `hash`。
6. **跨平台脚本兼容**：使用 `#!/usr/bin/env bash` + `set -euo pipefail`，兼容 Bash 3.2+（macOS & Linux），优先读取上游官方 `SHA256SUMS` 或使用 `nix store prefetch-file` / `nix flake prefetch` 计算 SRI 哈希。
7. **例外情况须显式说明**：若某个带上游的包确实不适合自动同步，必须在对应包目录注释与 PR 说明中给出明确理由。

> **当前存量待补齐提示**（后续维护或修改以下包时应逐步补齐自动同步脚本）：`enji`、`denial-apps`、`phonewave`、`droidloom`、`qcom-mobile`（非 `BASE.env` 追踪项）。

---

## 4. 开发、验证与 PR 工作流约束

1. **分支与 PR 纪律**：
   - 所有改动走独立特性分支 + PR 触发 CI 验证；**严禁未经用户明确许可直接向 `main` push 或跳过 CI**。
   - CI 通过且二进制缓存推送完成后，再由维护者（或按指令）**squash merge** 并清理远端分支；死胡同实验提交在合入前整理干净。
   - **禁止提交无关或本地状态文件**（如 `.deja/`、`result`、临时补丁）。
2. **提 PR 前本地必检项**：
   - 新增文件已 `git add`；
   - 对所有受影响架构执行 `nix eval --raw .#packages.<system>.<pkg>.drvPath`（确认无求值报错、无意外触发大体积 IFD 下载）；
   - 在本机匹配架构执行真实 `nix build -L --no-link .#packages.<system>.<pkg>` 并验证 `installCheckPhase` 与 `ldd` / wrapper 环境变量；
   - 若修改了 shell / Python 脚本或 workflow，执行 `bash -n`、`python3 -m py_compile` 及 `actionlint`（如已安装）；
   - 核对是否已在 `flake.nix`、对应 `.github/workflows/*.yml` 的构建 slot、以及自动同步流程中完整注册；
   - 涉及架构/包清单/CI 拓扑变更时，同步更新 `README.md` 与 `AGENTS.md`。
