## 变更说明

<!-- 简述本次新增/修改的包、脚本或 CI 变更 -->

## 规范自检（对照 `AGENTS.md`）

- [ ] **目录与命名**：单文件/目录/同源域拆分合理；通用包与脚本未硬编码单机型名（仅单机型专属资产使用机型前缀）
- [ ] **零 IFD / 缓存命中不拉源码**：未对大体积上游 derivation 使用 `builtins.path`/`readDir`/`readFile`/`pathExists`，所有外部源均锁定 SRI `sha256-...` 哈希
- [ ] **变更隔离**：共享 monorepo 已按独立切片锁定 `rev` + `hash`，不会因无关提交触发全仓重编；未导致 CI 与消费端 `outPath` 分叉
- [ ] **Action 与缓存拆分**：已在对应 workflow 中挂入合理架构/资源的 Job 并通过 `scripts/ci-build-and-push.sh` 注册 slot（重型构建已独立拆分）
- [ ] **上游自动同步**：有外部上游的包已新增/接入 `scripts/update-<pkg>.sh` 并同步至 `prepare`、artifact 与 `commit-lock`（如无，请在下方写明豁免理由）
- [ ] **Nixpkgs 质量规范**：已补齐 `meta`（含 `license`/`platforms`/`mainProgram`/`sourceProvenance`）、运行期依赖与 `doInstallCheck = true` 自检；二进制重打包优先 `.deb`
- [ ] **本地验证**：已 `git add` 新文件并通过目标架构 `nix eval` / 本机 `nix build` / 脚本语法检查（`bash -n`、`py_compile`）

### 自动同步豁免说明（如适用）

<!-- 若本次新增/调整的有上游包未提供自动同步脚本，请说明原因 -->
