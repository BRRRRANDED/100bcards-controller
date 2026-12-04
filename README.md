# 100BCards 抽卡控制台

适用于 Windows 的第三方桌面工具，用来操作 100bcards.com 的正常游戏界面。通过控制台可以暂停或继续抽卡、打开图鉴、查看市场倒计时和 SSR / UR 出货记录。程序会按游戏规则切换卡面，并领取可用的免费卡包和升级宝箱。

## 下载和打开

1. 安装 Google Chrome。控制台适用于 Windows 10 或 Windows 11，使用 Windows 自带的 PowerShell。
2. 从 [Releases](https://github.com/BRRRRANDED/100bcards-controller/releases) 下载 Windows ZIP。把整个 ZIP 解压到自己有写权限的文件夹。
3. 双击 `Open-100BCardsPanel.cmd`，然后点 **开始抽卡**。每轮默认运行 24 小时。开始前可以自定义小时和分钟，运行中也可以暂停或结束。
4. 想要桌面入口，可以双击 `Create-DesktopShortcut.cmd`。移动解压目录后，需要重新创建快捷方式。

如果 Windows 给已验证的下载包添加了文件锁，可在**这个 ZIP 文件**的「属性」窗口勾选「解除锁定」，然后重新解压。发布页提供 ZIP 的 SHA-256，用于核对下载文件。

## 运行和存档

- 第一次进入游戏需要能打开 [100bcards.com](https://100bcards.com/)。
- 在主界面可以为当前存档设置「优先开包」和「包数上限」。优先项使用游戏货架中实际已有的指定卡包，缺货时按游戏当前卡包处理。包数上限填 0 表示只按时间结束。设定上限后，控制台会翻完最后一包并退出。概率和单包张数由游戏等级和包种决定。
- 进入图鉴时暂停自动抽卡，回主页恢复。冷却期间会短暂核对图鉴中的实际 SSR / UR 持有数量。出货记录只登记开包现场的新 SSR / UR。
- 点击 **迷你窗口** 或 **缩到托盘** 可以收起控制台。快速模式使用游戏自带的减少动画选项，领取间隔由游戏决定。
- 前世回忆包和同名之缘包默认填写虚构昵称，可以在控制台改用固定姓名或手动填写。设置存放在本机。
- 通过「存档与礼物 → 存档」创建和切换本地存档。更新时，结束本轮并等 Chrome 退出，再把旧版本的完整 `data` 文件夹复制到新版解压目录。原存档沿用旧位置，新档保存在 `data/slots/`，设置和出货记录随存档分开保存。备份可用相同方式复制完整的 `data` 文件夹，保存在自己控制的位置。
- 关闭控制台窗口后，本轮可以在后台继续。点 **结束本轮** 才会停止抽卡。Windows 重启并重新登录后，可重新打开控制台，从原存档开始新一轮。
- 只在自己的设备和存档上使用，遵守游戏官网的规则。 [游戏使用条款](https://100bcards.com/terms)

## 离线备份和恢复

结束本轮并等游戏关闭。在「存档与礼物 → 备份」点「备份当前档」。恢复时在同一页选一个备份并点「恢复所选备份」。控制台会直接切到恢复档，需要退回时在「存档」列表选择之前的存档。备份与恢复都可以断网操作，恢复档使用已备份的游戏进度和控制台设置，独立记录之后的出货。

备份存放在本机 `data/backups/`，包含专用游戏浏览器的站点存储和本档的控制台设置。升级或在自己的设备间迁移时，游戏退出后复制完整的 `data` 文件夹。

## 礼物清单

1. 用需要收卡的存档启动游戏，切到游戏主页。
2. 在「存档与礼物 → 礼物」粘贴分享者公开提供的游戏官网礼物代码，每行一条。也可导入 UTF-8 TXT。整理清单时可以加 `SSR` 或 `UR` 前缀供自己辨认，稀有度以领取后的正式卡面为准。
3. 点「按清单领取」。控制台暂停开包，依次调用游戏的礼物界面。重复代码会合并，已拥有或无法识别的礼物会跳过，达到本日限额时结束。运行记录会显示领取结果，礼物不会写进抽卡出货记录。
4. 如游戏还显示礼物弹窗，用游戏里的关闭操作或 Esc 返回主页，再从控制台继续抽卡。

## 源码和许可

自动点击限定在游戏官网的已识别控件上。Chrome 使用独立配置和本地私有管道，出货记录保留在本机。公开包只包含本工具的程序、原创图标、测试和说明。游戏内容和商标的权利归各自权利人所有。工具代码和原创图标采用 [MIT 许可](LICENSE)。

[安全问题和报告方式](SECURITY.md)

## English quick start

Use Windows 10 or 11 with Google Chrome. Download the Windows ZIP from Releases and extract it to a writable folder. Open `Open-100BCardsPanel.cmd` and choose **开始抽卡** (Start). The default session duration is 24 hours and can be changed before starting. Set an optional pack limit to finish the last pack and stop. The save manager creates isolated local saves. It also accepts text lists of gift codes shared by other players, subject to the game's limits. Your save and draw history are stored locally in `data/`. This project is an independent controller for the game’s normal interface.

## 本地测试

维护者可在 Windows PowerShell 中运行以下命令。测试在临时 Chrome 配置中使用模拟页面，结束后清理自己的临时目录。

    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\tests\Smoke.ps1