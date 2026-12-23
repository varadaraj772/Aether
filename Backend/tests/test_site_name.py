"""Guards the signals Google uses to pick the site name (landing/index.html)."""

import json
import re
import unittest
from pathlib import Path

LANDING = Path(__file__).resolve().parents[2] / "landing"
SITE_NAME = "Aether"
HOST = "aether.varada.me"


def _blocks(html):
    return [json.loads(m) for m in re.findall(r'<script type="application/ld\+json">\s*(.*?)\s*</script>', html, re.S)]


def _nodes(html):
    nodes = []
    for block in _blocks(html):
        nodes.extend(block.get("@graph", [block]))
    return nodes


class SiteNameTests(unittest.TestCase):
    def setUp(self):
        self.home = (LANDING / "index.html").read_text(encoding="utf-8")

    def test_exactly_one_website_block_on_homepage_only(self):
        websites = [n for n in _nodes(self.home) if n.get("@type") == "WebSite"]
        self.assertEqual(len(websites), 1)
        for page in LANDING.glob("*/index.html"):
            others = [n for n in _nodes(page.read_text(encoding="utf-8")) if n.get("@type") == "WebSite"]
            self.assertEqual(others, [], page)

    def test_website_block_matches_spec(self):
        site = next(n for n in _nodes(self.home) if n.get("@type") == "WebSite")
        self.assertEqual(site["name"], SITE_NAME)
        self.assertEqual(site["alternateName"], [HOST])
        self.assertEqual(site["url"], f"https://{HOST}/")

    def test_personal_name_never_in_site_name_signals(self):
        site = next(n for n in _nodes(self.home) if n.get("@type") == "WebSite")
        flat = json.dumps(site)
        self.assertNotIn("Varada", flat)
        self.assertIn("publisher", site)
        self.assertEqual(set(site["publisher"]), {"@id"})  # reference only, no inline name
        og = re.search(r'<meta property="og:site_name" content="([^"]*)"', self.home).group(1)
        self.assertEqual(og, SITE_NAME)
        self.assertNotIn("Varada", og)

    def test_title_and_brand_agree(self):
        title = re.search(r"<title>(.*?)</title>", self.home, re.S).group(1)
        self.assertTrue(title.startswith(SITE_NAME), title)
        for meta in ("application-name", "apple-mobile-web-app-title"):
            self.assertIn(f'<meta name="{meta}" content="{SITE_NAME}"', self.home)
        manifest = json.loads((LANDING / "site.webmanifest").read_text(encoding="utf-8"))
        self.assertEqual(manifest["name"], SITE_NAME)

    def test_person_block_is_separate_and_referenced_by_id(self):
        nodes = _nodes(self.home)
        person = next(n for n in nodes if n.get("@type") == "Person")
        self.assertEqual(person["@id"], "https://varada.me/#person")
        referencing = [n for n in nodes if n.get("publisher", {}).get("@id") == person["@id"]]
        self.assertTrue(referencing)


if __name__ == "__main__":
    unittest.main()
