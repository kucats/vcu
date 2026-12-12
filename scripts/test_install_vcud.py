"""Exercise the installer in a disposable home with no access to launchd."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class InstallTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        repo = Path(__file__).resolve().parents[1]
        for name in ("scripts/install-vcud.sh", "packaging/vcud.plist.in"):
            (self.root / name).parent.mkdir()
            shutil.copyfile(repo / name, self.root / name)
        build = self.root / ".build/release"
        build.mkdir(parents=True)
        for binary in ("vcud", "vcu-mcp"):
            (build / binary).touch()

        # Restrict PATH to the tools below. Never fall through to a real launchctl.
        tools = self.root / "bin"
        tools.mkdir()
        for tool in ("chmod", "cp", "dirname", "id", "mkdir", "sed"):
            (tools / tool).symlink_to(shutil.which(tool))
        for tool in ("codesign", "sleep"):
            (tools / tool).symlink_to("/usr/bin/true")
        launchctl = tools / "launchctl"
        launchctl.write_text("""#!/bin/bash
echo "$@" >> "$HOME/calls"
case "$1" in
    bootout) [[ $MODE != fresh ]] ;;
    print)
        [[ $2 == */test.vcud ]] || exit 9
        [[ $MODE == stuck ]] && exit 0
        [[ $MODE == delayed && ! -e $HOME/ready ]] || exit 1
        : > "$HOME/ready" ;;
    bootstrap)
        [[ $MODE != stuck && $MODE != failed ]] || exit 5
        [[ $MODE != delayed || -e $HOME/ready ]] || exit 5 ;;
    enable) exit 0 ;;
    *) exit 9 ;;
esac
""")
        launchctl.chmod(0o700)

    def install(self, mode):
        result = subprocess.run(
            ["/bin/bash", "scripts/install-vcud.sh"], cwd=self.root,
            env={"HOME": str(self.root), "PATH": str(self.root / "bin"),
                 "VCU_LABEL": "test.vcud", "MODE": mode},
            capture_output=True, text=True, timeout=30,
        )
        self.calls = (self.root / "calls").read_text().splitlines()
        return result

    def test_reinstall_waits_for_old_service(self):
        result = self.install("delayed")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([s.split()[0] for s in self.calls],
                         ["bootout", "print", "print", "bootstrap", "enable"])

    def test_fresh_install(self):
        result = self.install("fresh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("test.vcud", self.calls[-1])

    def test_stuck_service_does_not_bootstrap(self):
        result = self.install("stuck")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("test.vcud", result.stderr)
        self.assertFalse(any(s.startswith("bootstrap") for s in self.calls))

    def test_bootstrap_failure_is_not_masked(self):
        result = self.install("failed")
        self.assertEqual(result.returncode, 5)
        self.assertTrue(self.calls[-1].startswith("bootstrap"))


if __name__ == "__main__":
    unittest.main()
