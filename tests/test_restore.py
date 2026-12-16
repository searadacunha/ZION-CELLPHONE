"""Transactional checks on synthetic journals. No ADB executable or device."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HEADER = "time\tgroup\top\ttarget\told\tnew\n"
FIRST = "t\tA\tsetting\tglobal/name\told\tmiddle\n"
SECOND = "t\tB\tsetting\tglobal/name\tmiddle\tnew\n"
BLOCK = "t\tA\tnetblock\torg.example\torg.example:allow\tfalse\n"
ALLOW = "t\tB\tnetallow\torg.example\torg.example:deny\ttrue\n"
CHAIN = "t\tA\tnetchain\tchain3\tfalse\ttrue\n"
FAKE = r"""
a() {
    echo "$*" >> calls
    [ "$*" != "${FAIL:-}" ] || return 7
    case "$*" in
      get-state) echo device ;;
      "shell settings get global name") echo old ;;
      "shell settings put "*) [ -z "${APPEND:-}" ] || printf '%s' "$APPEND" >> restore/journal.tsv ;;
      "shell pm list packages -U org.example") echo "package:org.example uid:11000" ;;
      "shell pm list packages org.example") echo package:org.example ;;
      "shell cmd connectivity get-package-networking-enabled org.example") echo "org.example:${NET:-deny}" ;;
      "shell cmd connectivity get-chain3-enabled") echo chain:enabled ;;
    esac
}
"""


class Restore(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        for file in ("restore/restore.sh", "restore/pending.awk", "privacy/firewall.sh", "debloat/ops.sh"):
            (self.root / file).parent.mkdir(exist_ok=True)
            shutil.copyfile(ROOT / file, self.root / file)
        (self.root / "adb.sh").write_text(FAKE)
        self.calls = self.root / "calls"
        self.calls.touch()
        self.journal = self.root / "restore/journal.tsv"
        self.journal.write_text(HEADER + FIRST + SECOND)

    def invoke(self, *args, script="restore/restore.sh", fail=False, **env):
        result = subprocess.run(["bash", script, *args], cwd=self.root, text=True,
                                capture_output=True, env={"PATH": os.environ["PATH"], **env})
        self.assertEqual(result.returncode != 0, fail, result)
        if fail:
            self.assertNotIn("\trestored\t", self.journal.read_text())
        return result.stdout

    def test_reverse_order_and_single_all_marker(self):
        self.invoke()
        self.assertEqual(self.calls.read_text().splitlines(), [
            "get-state", "shell settings put global name 'middle'", "shell settings put global name 'old'"])
        self.assertEqual(self.journal.read_text().count("\tALL\trestored\t"), 1)

    def test_dry_run_never_contacts_phone(self):
        old = self.journal.read_bytes()
        self.assertIn("would: settings put global name 'middle'", self.invoke("--dry-run", "B"))
        self.assertEqual(self.calls.read_text(), "")
        self.assertEqual(self.journal.read_bytes(), old)

    def test_first_command_failure_stops_and_preserves_journal(self):
        old = self.journal.read_bytes()
        self.invoke(FAIL="shell settings put global name 'middle'", fail=True)
        self.assertNotIn("name 'old'", self.calls.read_text())
        self.assertEqual(self.journal.read_bytes(), old)

    def test_journal_grew_before_marker(self):
        self.invoke(APPEND=BLOCK, fail=True)
        self.assertTrue(self.journal.read_text().endswith(BLOCK))

    def test_unknown_operation_rejected_before_valid_rows(self):
        self.journal.write_text(HEADER + FIRST.replace("setting", "unknown") + SECOND)
        self.invoke(fail=True)
        self.assertEqual(self.calls.read_text(), "")

    def test_partial_final_record_rejected(self):
        self.journal.write_text(HEADER + FIRST + SECOND.rstrip("\n"))
        self.invoke(fail=True)
        self.assertEqual(self.calls.read_text(), "")

    def test_bad_header_rejected(self):
        self.journal.write_text("invalid\n" + FIRST)
        self.invoke(fail=True)
        self.assertEqual(self.calls.read_text(), "")

    def test_closed_group_not_replayed(self):
        self.invoke("B")
        old = self.journal.read_bytes()
        self.calls.write_text("")
        self.invoke("B")
        self.assertEqual(self.calls.read_text(), "")
        self.assertEqual(self.journal.read_bytes(), old)
        self.invoke("A")
        self.assertIn("name 'old'", self.calls.read_text())

    def test_only_new_rows_after_full_restore(self):
        self.invoke()
        self.calls.write_text("")
        with self.journal.open("a") as out:
            out.write(SECOND)
        self.invoke()
        self.assertNotIn("name 'old'", self.calls.read_text())
        self.assertIn("name 'middle'", self.calls.read_text())

    def test_cannot_clobber_newer_setting(self):
        self.invoke("A", fail=True)
        self.assertEqual(self.calls.read_text(), "")

    def test_cannot_disable_chain_under_newer_block(self):
        self.journal.write_text(HEADER + CHAIN + BLOCK.replace("\tA\t", "\tB\t"))
        self.invoke("A", fail=True)
        self.assertEqual(self.calls.read_text(), "")

    def test_network_restores_actual_prior_value(self):
        self.journal.write_text(HEADER + BLOCK.replace(":allow", ":deny"))
        self.invoke()
        self.assertIn("set-package-networking-enabled false org.example", self.calls.read_text())

    def test_silent_package_restore_failure(self):
        self.journal.write_text(HEADER + BLOCK)
        self.invoke(fail=True, NET="deny")
        self.assertIn("set-package-networking-enabled true org.example", self.calls.read_text())

    def test_silent_chain_restore_failure(self):
        self.journal.write_text(HEADER + CHAIN)
        self.invoke(fail=True)
        self.assertIn("set-chain3-enabled false", self.calls.read_text())

    def test_undoing_later_allow_preserves_earlier_block(self):
        self.journal.write_text(HEADER + BLOCK + ALLOW)
        self.invoke("B")
        self.assertIn("org.example:deny", self.invoke("status", script="privacy/firewall.sh"))

    def test_unknown_network_state_cannot_change_phone(self):
        self.journal.write_text(HEADER)
        self.invoke("block", "org.example", script="privacy/firewall.sh", NET="unknown", fail=True)
        self.assertNotIn("set-package", self.calls.read_text())
        self.assertEqual(self.journal.read_text(), HEADER)

    def test_no_setting_write_after_read_failure(self):
        self.invoke(". ./adb.sh; . debloat/ops.sh; op_setting global name new",
                    script="-c", FAIL="shell settings get global name", fail=True)
        self.assertNotIn("settings put", self.calls.read_text())

    def test_no_change_when_record_cannot_be_written(self):
        self.invoke(". ./adb.sh; . debloat/ops.sh; log() { return 1; }; op_setting global name new",
                    script="-c", fail=True)
        self.assertNotIn("settings put", self.calls.read_text())

    def test_no_write_to_malformed_journal(self):
        self.journal.write_text(HEADER + "cut\n" + FIRST)
        self.invoke(". ./adb.sh; . debloat/ops.sh; op_setting global name new", script="-c", fail=True)
        self.assertNotIn("settings put", self.calls.read_text())


if __name__ == "__main__":
    unittest.main()
