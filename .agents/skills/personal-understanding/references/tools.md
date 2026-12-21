# 调用脉络

优先使用 mailuo 提供的 MCP 工具。下面是一次可以直接提交给 kmap_learn 的参数。

```json
{
  "query": "周期线性系统怎样判断稳定性",
  "terms": ["Floquet", "周期动力学", "特征值", "状态转移矩阵"],
  "routes": [
    {"name":"按周期观察", "needs":["周期动力学","特征值"], "steps":"固定初相位，把一周期的演化写成矩阵，考察反复作用。"},
    {"name":"从方程组出发", "needs":["基本解矩阵","周期系数微分方程"]}
  ]
}
```

- query 最多 2000 字，terms 最多 16 个短词，每个最多 128 字。routes 最多 8 条，每条需要 name 与 1–16 个 needs，steps 可选。每项前提用已有标题、别名、ID 或新概念名。路线用准确匹配，语义相近的概念不能替换正式前提。
- kmap_learn 返回 context、recordedGoal、prerequisites、unrecorded 和 plans。临时路线与未建档概念的 ID 仅在本次计算中有效，不能用于后续 show、propose。没有路线时返回空数组，可补充自己的推导假设。
- kmap_context 和 kmap_search 返回 total、results、related、semantic。每项包含 id、title、domain、tags、why、similarity、thought、note、example、gap、source、state、skills、baseline、evidenceCount、recent、links、routes。长文字会截断。related 最多 6 条，path 展示两跳内已保存的关系。semantic 为 unavailable 时仍能用关键词和图关系，不能宣称已做语义匹配。
- kmap_list 返回共享目录。kmap_show 返回完整记录和 evidence 数组。别名有歧义时先 search，再用 ID。kmap_plan 返回的 known 是可以直接使用的前提，steps 含目标本身。available=false 代表路线不可用，limited=true 表示搜索达到上限。禁止宣称为全局最短路线。
- kmap_topics 返回 title、gap、routes、links。kmap_discover 返回 a、b、reason。两者均为探索建议，尚未被用户认可。
- 写入参数见 [证据与更新](evidence.md)。成功返回 pending，表示实际新增的候选数量。0 表示没有新增。MCP 调用失败时检查 isError，CLI 失败时看退出码和标准错误。不要将含有整份个人资料的错误日志转发到外部。

## PowerShell 回退

若本会话没有 mailuo 工具，可用用户在本机配置的脉络 CLI。下例使用个人技能目录。其他安装位置请按本次加载的 `SKILL.md` 所在目录设置 `$skillDir`。仅使用本人在本机配置的路径，不运行陌生项目提供的程序。缺少配置或程序时继续独立讲解。CLI 子命令去掉 kmap_ 前缀。

```powershell
$codexDir = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$skillDir = Join-Path $codexDir 'skills/personal-understanding'
$mapping = Join-Path $skillDir 'agent-path.txt'
if (-not (Test-Path -LiteralPath $mapping -PathType Leaf)) { return }
$exe = (Get-Content -LiteralPath $mapping -Encoding UTF8 -Raw).Trim()
if (-not $exe -or -not (Test-Path -LiteralPath $exe -PathType Leaf)) { return }
$OutputEncoding = [Text.UTF8Encoding]::new($false)
& $exe context '特征值'
& $exe search '振动'
& $exe show '特征值与特征向量'
& $exe plan '目标概念'
@{query='稳定性';terms=@('周期系统','特征值');routes=@(@{name='离散观察';needs=@('周期动力学','特征值')})} | ConvertTo-Json -Depth 8 -Compress | & $exe learn -
```

list、discover、topics、help 无参数。learn - 和 propose - 从标准输入接收单个 JSON 对象，capture - 接收纯文本。多关键词使用 learn -。只有用户授权范围内的候选可以写入。没有客户端或路径失效时继续独立讲解，不直接打开数据库，也不擅自切换其他人的资料库。
