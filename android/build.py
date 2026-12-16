"""Build and sign the native client with JDK 17+ and Android SDK 35."""
import os
import secrets
import subprocess
import tempfile
import zipfile
from pathlib import Path

root = Path(__file__).resolve().parent
src = root / "app/src/main"
out = root.parent / "build/android-apk"
out.mkdir(parents=True, exist_ok=True)
sdk = Path(os.environ.get("ANDROID_HOME") or out.parent / "android-sdk")
tools = sdk / "build-tools/35.0.0"
platform = sdk / "platforms/android-35/android.jar"
apk = out / "MediaBox-1.0.0.apk"
keys = root / ".signing"
key = keys / "local.p12"
password = keys / "pass.txt"


def run(*args):
    cmd = [os.path.relpath(a, root) if isinstance(a, Path) and a.is_relative_to(root.parent) else str(a) for a in args]
    cmd[0] = str(args[0])
    subprocess.run(cmd, cwd=root, check=True)


with tempfile.TemporaryDirectory(dir=out) as tmp:
    t = Path(tmp)
    for sub in ("gen", "classes", "dex"):
        (t/sub).mkdir()
    run(tools/"aapt2", "compile", "--dir", src/"res", "-o", t/"res.zip")
    run(tools/"aapt2", "link", "-o", t/"base.apk", "-I", platform,
        "--manifest", src/"AndroidManifest.xml", "-A", src/"assets",
        "--java", t/"gen", t/"res.zip")
    run("javac", "-encoding", "UTF-8", "--release", "8", "-classpath", platform,
        "-d", t/"classes", *(src/"java").rglob("*.java"), *(t/"gen").rglob("*.java"))
    with zipfile.ZipFile(t/"app.jar", "w") as archive:
        for f in (t/"classes").rglob("*.class"):
            archive.write(f, f.relative_to(t/"classes"))
    run("java", "-cp", tools/"lib/d8.jar", "com.android.tools.r8.D8", "--min-api", 29,
        "--lib", platform, "--output", t/"dex", t/"app.jar")
    with zipfile.ZipFile(t/"base.apk", "a") as archive:
        archive.write(t/"dex/classes.dex", "classes.dex", zipfile.ZIP_DEFLATED)
    run(tools/"zipalign", "-f", "-p", "4", t/"base.apk", t/"aligned.apk")
    keys.mkdir(exist_ok=True, mode=0o700)
    if not key.exists() and not password.exists():
        password.write_text(secrets.token_urlsafe(32), encoding="ascii")
    os.environ["MEDIABOX_PASS"] = password.read_text(encoding="ascii").strip()
    if not key.exists():
        run("keytool", "-genkeypair", "-alias", "mediabox", "-keyalg", "RSA",
            "-keysize", 3072, "-validity", 10000, "-keystore", key, "-storetype",
            "PKCS12", "-storepass:env", "MEDIABOX_PASS", "-dname", "CN=MediaBox Android")
    signer = ["java", "-jar", tools/"lib/apksigner.jar"]
    run(*signer, "sign", "--ks", key, "--ks-pass", "env:MEDIABOX_PASS",
        "--out", t/"signed.apk", t/"aligned.apk")
    run(*signer, "verify", "--verbose", t/"signed.apk")
    (t/"signed.apk").replace(apk)
    print(apk.name)
