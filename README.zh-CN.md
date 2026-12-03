# SvnDock

[English](README.md)

SvnDock 是面向多工作副本开发者的原生 macOS Subversion 客户端，使用简体中文界面。

- 一眼查看各工作副本的实际变更、冲突和传入更改。仅换行符不同的文件单独列出，默认不勾选提交。
- 并排查看差异，按文件提交，更新到指定修订并查看结果，或在工作区检出、添加、还原和忽略文件。
- 搜索修订历史，比较两个修订，逐行追溯，撤销修订，或还原指定文件的历史版本。
- 在内置三方编辑器里合并文本，检查并处理二进制、属性和树冲突。
- 在活动面板中把工作副本恢复到某次本地操作之前。SvnDock 会在更新、解决冲突、还原等操作前克隆工作副本；快照仅保留到本次退出，需要 APFS 卷。
- 在“设置 → 外观”中切换系统、Linear、Raycast、Vercel 四套主题，并可固定浅色或深色。各主题的状态颜色保持一致。
- 在 Finder 中查看角标、使用右键命令。应用可在后台运行，也可从菜单栏打开。

## 安装或升级

需要 macOS 14 或更高版本，以及 Subversion 1.10 或更高版本。从仓库的 Releases 页面下载适合你的 Mac 架构的 ZIP。软件包使用 ad-hoc 签名，供个人和团队内部使用。首次打开时，macOS 可能要求手动允许。

1. 退出正在运行的 SvnDock，包括预览版或 0.5.0。解压下载的软件包，替换 `/Applications/SvnDock.app`。
2. 首次启动正式版，核对工作副本列表。SvnDock 会合并 0.5.0 中遗漏的已启用工作副本。若有旧数据，活动面板会显示旧登记表和草稿的备份目录，缺省为 `~/Library/Application Support/SvnDock/Legacy-0.5-backup/`。
3. 在 SvnDock 的 Finder 设置中打开系统的扩展设置，启用 Finder 扩展 **SvnDock**。若之前启用了 **SvnDock Preview**，请关闭它。核对角标与右键命令能否打开对应工作副本。

正式版与命令行共用 `~/.subversion`，沿用已保存的登录、已信任的证书、auto-props、全局忽略和代理设置。选择记住登录时，由 SVN 使用钥匙串和认证缓存。

遇到文本与属性混合冲突时，SVN 命令行可能未报告属性拒绝文件的路径，`.prej` 仍可能列在“未纳管”中。

## 构建与验证

安装 Xcode 27.2、XcodeGen 和 Subversion，在仓库根目录运行以下命令。

```sh
Scripts/check-source.py
Scripts/test.sh
Scripts/test.sh -c release
Scripts/build.sh
```

构建完成后会打印 `.build/app/` 下已签名应用的路径。测试使用临时仓库、隔离的用户目录和私有 SVN 配置。每次推送到 `main`（仅改文档的除外）都会运行发布工作流：在最新的 `v*` 标签基础上把补丁号加 1，测试并打包该提交，然后打标签发布。要升级次版本或主版本，修改 `project.yml` 中的 `MARKETING_VERSION`。

参见[架构](Docs/Architecture.md)、[设计](DESIGN.md)、[重建规范](Docs/Rebuild/README.md)和[贡献指南](CONTRIBUTING.md)。
