from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from release_notes import parse_release_notes, write_platform_notes
from generate_release_notes import tag_matches_platform, release_version


class ReleaseNotesTests(unittest.TestCase):
    def parse(self, content):
        with TemporaryDirectory() as directory:
            path = Path(directory) / "RELEASE_NOTES.md"
            path.write_text(content, encoding="utf-8")
            return parse_release_notes(path)

    def notes(self, zh="- 更新", en="- Update"):
        return ("# MeloX Release Notes / MeloX 更新日志\n\n## macOS\n\n"
                f"### 简体中文\n\n{zh}\n\n### English\n\n{en}\n")

    def test_parses_only_macos_with_both_languages(self):
        sections = self.parse(self.notes())
        self.assertEqual(set(sections), {"macos"})
        self.assertEqual(sections["macos"], {"zh-Hans": ["- 更新"], "en": ["- Update"]})

    def test_rejects_mobile_heading(self):
        with self.assertRaisesRegex(ValueError, "Unknown heading"):
            self.parse(self.notes().replace("## macOS", "## iOS + Apple Watch"))

    def test_rejects_missing_platform(self):
        with self.assertRaises(ValueError):
            self.parse("# MeloX Release Notes / MeloX 更新日志\n")

    def test_rejects_missing_translation(self):
        with self.assertRaisesRegex(ValueError, "missing language sections"):
            self.parse(self.notes().split("### English")[0])

    def test_rejects_different_entry_counts(self):
        with self.assertRaisesRegex(ValueError, "matching entry counts"):
            self.parse(self.notes(zh="- 第一条\n- 第二条"))

    def test_rejects_empty_notes(self):
        with self.assertRaisesRegex(ValueError, "cannot be empty"):
            self.parse(self.notes(zh="", en=""))

    def test_rejects_non_list_entries(self):
        with self.assertRaisesRegex(ValueError, "Markdown list item"):
            self.parse(self.notes(zh="不是列表"))

    def test_exports_bilingual_markdown(self):
        with TemporaryDirectory() as directory:
            out = Path(directory) / "notes.md"
            write_platform_notes(self.parse(self.notes())["macos"], out)
            self.assertEqual(out.read_text(), "## 简体中文\n\n- 更新\n\n## English\n\n- Update\n")

    def test_mac_tags_and_build_version(self):
        self.assertTrue(tag_matches_platform("v0.5.0_mac", "macos"))
        self.assertFalse(tag_matches_platform("v0.5.0", "macos"))
        self.assertEqual(release_version("9100500"), "0.5.0")

    def test_marketing_version_can_advance_independently_of_build_counter(self):
        self.assertEqual(release_version("9100501", "0.4.2"), "0.4.2")
        with self.assertRaises(ValueError):
            release_version("9100501", "0.4")
        with self.assertRaises(ValueError):
            release_version("invalid", "0.4.2")

    def test_repository_notes_have_matching_translations(self):
        sections = parse_release_notes(Path(__file__).resolve().parents[2] / "RELEASE_NOTES.md")
        self.assertEqual(len(sections["macos"]["zh-Hans"]), len(sections["macos"]["en"]))


if __name__ == "__main__":
    unittest.main()
