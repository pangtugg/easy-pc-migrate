# _shared — 每跑一次都不变的东西

这里放「约束」而不是「产物」。产物在各自阶段的文件夹里，或者在工作区的输出目录。

## 有什么

| 文件 | 是什么 | 谁改它 |
|---|---|---|
| `sources.json` | 清单：每条的源路径、目标位置、`license`、`tierHint`、`sizeMB`、是否带 | 加软件、调配默认勾选时 |
| `sources.example.json` | 上一份的脱敏版，公开库用这个 | 改了 `sources.json` 结构后同步 |
| `规则-带与不带.md` | 判定依据的简版，改动前先读 | 规则变了才改 |
| `ui/ui-engine.ps1` | 共用库：面板渲染、门槛、提权、选目录、清单生成、安全类识别 | 改界面或判定时 |
| `ui/panel-template.html` | 面板模板，`ui-engine.ps1` 往里填状态 | 改面板样式时 |
| `ui/select-bundles.hta` | 勾选窗口，读 `bundles-list.json` | 改勾选交互时 |
| `ui/app-icon.ico` | 图标，快捷方式指向它 | 换图标时 |

## 运行时会往里写东西

`ui/` 下这几个是跑起来才有的，不是源文件，别当成资产：`panel-state.json`、`panel.html`、`panel.lnk`、`bundles-list.json`、`pack-selection.json`、`pack-target.json`、`ps77-ready.json`、`打包日志.txt`。删了会自动重建，只是丢了当前进度。

## 两条约束

**改判定规则，先改这里再改代码。** 清单是数据，代码只负责按数据行事。想让某个闭源件默认勾上，加一个 `tierHint: "reco"` 就够了，别去改 `ui-engine.ps1`。

**`sources.json` 不进公开仓库。** 里面有本机绝对路径和用户名。公开的是 `sources.example.json`。

## 相关

判定依据的完整版在 `docs/04-规则口径.md`，比 `规则-带与不带.md` 详细。
