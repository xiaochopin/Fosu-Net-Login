## Fosu-Net-Login🐱

一个简单、轻量的佛山大学校园网登录脚本集合。该仓库包含 Windows 和类 Unix 的示例脚本。

### 特色😘

- 通过探测网络是否被 eportal 劫持来判断登录状态，避免重复登录操作。
- 自动向 eportal 申请 RSA 公钥并加密密码，**无需再用浏览器开发者工具手工抓取 Cookie**。
- `wlanuserip`、`mac` 等参数从劫持重定向地址中实时获取，换 IP、换 AP 都不会失效。
- 支持安装后台自动重连任务，掉线后自动恢复，全程无窗口。

### 目录结构🧱

- `login.bat` - Windows 入口脚本。
- `login.ps1` - Windows 核心逻辑（由 `login.bat` 调用）。
- `login.sh` - Unix shell 脚本（可在 Linux / macOS / WSL 中使用）。
- `config.example.ini` - 配置模板，复制为 `config.ini` 后填写。

### 快速开始👽

1. 复制 `config.example.ini` 为 `config.ini`，填入你的学号和密码。

2. 双击 `login.bat`（或执行 `./login.sh`）即可登录。脚本检测到已联网会直接退出。

3. 确认登录正常后，可按下一节开启自动重连。

`config.ini` 已被 `.gitignore` 忽略，请不要把真实凭据提交到仓库。

### 自动重连🔄

| 命令 | 作用 |
| --- | --- |
| `login.bat` | 只检测并登录一次，不常驻 |
| `login.bat install` | 安装后台任务，按 `INTERVAL` 定期检测并重连 |
| `login.bat status` | 查看后台任务状态 |
| `login.bat uninstall` | 删除后台任务 |

`login.sh` 支持同样的四个子命令。除单次登录外，其余三个都需要管理员权限（任务以 SYSTEM 身份运行，普通权限读不到），脚本会自动请求提权。

间隔与开关在 `config.ini` 中配置：

- `INTERVAL` - 检测间隔，单位分钟，范围 1-1440，默认 5。修改后需重新执行 `install`。
- `AUTO_LOGIN` - 设为 `0` 时拒绝安装后台任务，可用来临时关闭自动重连。

Windows 下任务以 SYSTEM 身份运行，不弹出任何窗口，登录桌面时也不会闪；运行日志写入 `logs/login.log`。Unix 下通过 crontab 调度，日志位置相同。

### 贡献👍

- 欢迎提交 Issue 或 Pull Request。请在 PR 中描述你的变更目的与测试步骤。

![](https://xiaochopin.dpdns.org/27BEF85870EE31F8312E33F2B9FF1F30.webp)

### 免责声明🙀

- 本项目仅为个人学习与便捷登录用途提供示例脚本。使用者须对其账号安全与合规性负责。

- 切勿将真实凭据以明文形式提交至仓库或在不可信环境中运行脚本。

- 请在遵守学校/服务提供方使用条款与相关法律法规的前提下使用本项目。作者不对因使用本项目产生的任何直接或间接损失承担责任。

### 许可证😋

- 本仓库采用 MIT 许可证，详见仓库根目录的 `LICENSE` 文件。

感谢使用！
