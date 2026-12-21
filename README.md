# 个人 Codex 技能

[AGENTS.md](AGENTS.md) 列出 13 个个人技能及适用场景。每个技能都在 [.agents/skills](.agents/skills) 下独立存放，包含 `SKILL.md`、`agents/openai.yaml` 和该技能用到的脚本、参考资料或测试样例。

## 复制使用

| 用途 | 复制方法 |
| --- | --- |
| 所有项目使用 | 将 `.agents/skills/` 下需要的技能文件夹复制到 `$CODEX_HOME/skills/`，默认是 `~/.codex/skills/` |
| 仅一个项目使用 | 将相同的技能文件夹复制到项目根目录的 `.agents/skills/` |
| 同时采用协作规范 | 按需将根目录 `AGENTS.md` 合并到 `$CODEX_HOME/AGENTS.md`（默认 `~/.codex/AGENTS.md`） 或目标项目的 `AGENTS.md` |

[Codex 文档](https://developers.openai.com/codex/skills/) 还列出了 `~/.agents/skills/` 作为个人技能目录。若已在该位置使用这些技能，直接在原位置更新，避免重复安装同名技能。复制时保留每个技能文件夹的完整内容。下载 ZIP 后请先解压，部分文件管理器需要开启显示隐藏文件才能看到 `.agents`。

在仓库根目录用 PowerShell 执行以下命令，可以将全部技能复制到个人目录。命令会更新同名文件，保留其他技能和本机配置。

```powershell
$codexDir = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$dest = Join-Path $codexDir 'skills'
New-Item -ItemType Directory -Path $dest -Force | Out-Null
Get-ChildItem -LiteralPath './.agents/skills' -Directory | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination $dest -Recurse -Force
}
```

在 Codex 中输入 `$explore-project`，尝试让它解释当前项目的核心问题和一条真实业务流程。若列表尚未刷新，重启 Codex。参见 [AGENTS.md 加载方式](https://developers.openai.com/codex/guides/agents-md/)。

## 需要外部工具的功能

| 技能 | 使用条件 |
| --- | --- |
| [个人理解](.agents/skills/personal-understanding/SKILL.md) | 检索和记录依赖脉络 `mailuo` MCP。也可将本机 CLI 的完整路径写入技能目录的 `agent-path.txt`。仓库不含个人笔记或数据库。 |
| [录屏转手册](.agents/skills/recording-to-manual/SKILL.md) | 导入录屏和建立索引使用 CaptureNotes 的 MaterialTool。可从交付目录定位工具，`local-tools.json` 由本机安装器生成。 |
| [多工作树协作](.agents/skills/multi-agent-git-workflow/SKILL.md) | 工作树管理脚本需要 Git 和 PowerShell。 |
| [发明专利撰写](.agents/skills/cn-invention-patent-drafting/SKILL.md) | DOCX 检查脚本使用 Python 3 标准库。专利材料仍需专业审核。 |
