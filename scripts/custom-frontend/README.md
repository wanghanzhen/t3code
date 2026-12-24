# Custom Frontend 自动同步

本 fork 的 `custom-frontend` 分支包含个人 Web UI 改动，以及一个 LaunchAgent：
它会在已安装的 T3 Code (Nightly) App 升级后，把本分支 rebase 到对应 nightly tag 并重新构建
`apps/web`（桌面 App 会将它作为 Custom Frontend 加载）。

## 安装（macOS）

```sh
git clone -b custom-frontend git@github.com:wanghanzhen/t3code.git
cd t3code
vp i
bash scripts/custom-frontend/install.sh
```

`install.sh` 会生成 `~/Library/LaunchAgents/com.t3-custom-frontend.sync.plist`、加载它，并立即执行一次同步。
该 LaunchAgent 监听已安装 App 的 `Info.plist` 和 App 目录，同时每 5 分钟轮询一次。

当 App 升级到新的 nightly 版本时，`sync.sh` 会：

1. 先从远端（tracking remote / `fork` / `origin`）同步 `custom-frontend`，复用其他电脑已经解决过的冲突；
2. 从 `origin` 拉取对应的 `v<version>` tag；
3. 把 `custom-frontend` 分支 rebase 到该 tag 上（遇到冲突或工作区不干净时会中止并通知）；
4. 如果 lockfile 有变化，重新安装依赖；
5. 重新构建 `apps/web`，构建失败会恢复到原来的分支状态。

同步成功时发送普通系统通知；失败或中止时会弹出必须点击确认的系统模态弹窗（无声音），避免错过通知。同一版本的失败只在首次弹窗，后续重试退回普通通知。

脚本不会自动推送，改动后请手动把 `custom-frontend` 推送到你的 fork。

可用环境变量覆盖默认配置：`T3_CUSTOM_FRONTEND_APP`、`T3_CUSTOM_FRONTEND_BRANCH`、
`T3_CUSTOM_FRONTEND_REPO`、`T3_CUSTOM_FRONTEND_STATE_DIR`、`T3_CUSTOM_FRONTEND_LAUNCHD_LABEL`。
