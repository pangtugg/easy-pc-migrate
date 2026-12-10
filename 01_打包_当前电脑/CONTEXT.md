# 01_打包_当前电脑 — 扫本机、勾选、出包

一件事：把当前电脑该带的东西收成一只移机包。

## 输入

- 本次：`_shared/sources.json`（清单、每条的目标路径、`tierHint`、`sizeMB`）
- 每次都用：`_shared/规则-带与不带.md`（判定依据）
- 每次都用：`_shared/ui/`（`ui-engine.ps1`、`panel-template.html`、`select-bundles.hta`、`app-icon.ico`）
- 每次都用：`_shared/ui/ps77-ready.json`（PowerShell 7.7 就绪凭证，没有就直接停）

不加载：`02_安装_目的电脑/` 下的任何东西，`docs/` 全量，`_archive/`。

## 过程

1. 先定包目录。没有 `-Pack` 参数就弹文件夹选择框，选完再提权。顺序不能反，提权之后拿不到原路径。
2. 跑 `pack-ui.ps1`。它先 `Require-PS77` 过门槛，过不了就写面板状态停在那儿。
3. 扫本机：按 `sources.json` 逐条找源文件，量体积，判分类、开源闭源、排版顺序。安全类和游戏类在这里就被踢进「强制排除」，不参与勾选。
4. 生成 `_shared/ui/bundles-list.json`，弹勾选窗口。用户可以整页默认，也可以逐项挑。勾选结果写 `pack-selection.json`。
5. 用户确认落盘位置，写 `_shared/ui/pack-target.json`。留空就交给目的电脑再问。
6. 调 `pack.ps1`：复制件到包的对应子目录，算 SHA256，写 `manifest.json` 和 `打包来源.txt`，最后打零压缩 tar。
7. 面板一路更新：现在做什么、第几个共几个、卡住的那行单独标红。完整日志落 `打包日志.txt`。

省空间不是目标。介质是 U 盘或移动硬盘，零压缩 tar 就够，别为压体积换时间和可靠性。

## 输出

- 移机包目录：`manifest.json`、`打包来源.txt`、根目录散放的安装件、零压缩 tar
- 运行痕迹：`_shared/ui/panel-state.json`、`panel.html`、`bundles-list.json`、`pack-selection.json`、`pack-target.json`、`打包日志.txt`

## 检查

跑完对一遍：manifest 里每个文件的 SHA256 和实际文件一致；`打包来源.txt` 有电脑名和时间；要带的项一个不少、强制排除的那几项一个没进。

不确定就先跑预演，`pack-ui.ps1 -Yes` 只扫不写，确认清单对了再真跑。
