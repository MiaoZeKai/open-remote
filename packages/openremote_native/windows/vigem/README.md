# 虚拟手柄驱动（ViGEmBus）

被控的 Windows 电脑通过 ViGEmBus 创建一个虚拟 Xbox 360 手柄，实现见 `virtual_gamepad.cpp`。更换驱动只需要改这个文件。

- `ViGEm/` 是 [ViGEmClient](https://github.com/nefarius/ViGEmClient) 提交 `b66d02d57e32cc8595369c53418b843e958649b4` 的驱动接口头文件，未改动，MIT 许可，见 `LICENSE.txt`。只用了接口定义，没有用它的库代码。
- 安装程序是 [ViGEmBus 1.22.0](https://github.com/nefarius/ViGEmBus/releases/tag/v1.22.0) 的官方签名版 `ViGEmBus_1.22.0_x64_x86_arm64.exe`，未改动，BSD-3-Clause 许可，见 `LICENSE-ViGEmBus.txt`。
- 安装程序的 SHA-256 为 `89220a7865076b342892f98865f3499fb7c4cfd673159e89d352c360fd014c6a`，与微软 winget 收录的一致。文件不放进仓库，构建时由 `apps/openremote/windows/CMakeLists.txt` 下载并核对，随应用装到 `vigembus\`。
- 应用不会自动安装驱动。用户在手机上点「安装手柄驱动」后，电脑运行 `open-remote service gamepad-install`，核对校验值，再由 Windows 询问是否允许。已经装过 ViGEmBus 的电脑直接使用。
- 上游已在 2023 年 11 月归档，不再更新。卸载在 Windows「已安装的应用」里进行。
