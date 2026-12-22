"""用 v2.2.6 的 ad hoc 签名打包 GitHub macOS 产物，保留本地开发签名。"""

import os
from pathlib import Path
import plistlib
import subprocess


def main():
    root = Path(__file__).resolve().parents[1]
    path = root / "macos/Runner/Release.entitlements"
    original = path.read_bytes()
    entitlements = plistlib.loads(original)
    # Xcode 对空的钥匙串共享组也要求开发描述文件。不可静默删除真实共享组。
    if entitlements.pop("keychain-access-groups", []) != []:
        raise SystemExit("已配置钥匙串共享组，请先为 CI 配置相应签名和描述文件。")

    try:
        path.write_bytes(plistlib.dumps(entitlements))
        subprocess.run(
            ["flutter", "build", "macos", "--release"],
            cwd=root,
            env={**os.environ, "FLUTTER_XCODE_CODE_SIGN_IDENTITY": "-"},
            check=True,
        )
    finally:
        path.write_bytes(original)

    app = root / "build/macos/Build/Products/Release/yibubang.app"
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)


if __name__ == "__main__":
    main()
