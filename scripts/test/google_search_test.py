"""Offline checks for the public GitHub Pages site and its Search Console scope."""
import json
from html.parser import HTMLParser
from pathlib import Path
import unittest
from xml.etree import ElementTree


DOCS = Path(__file__).resolve().parents[2] / "docs"
SITE = "https://ghkdqhrbals.github.io/buddy-studdy/"


class Page(HTMLParser):
    def __init__(self, file):
        super().__init__()
        self.meta = {}
        self.canonicals = []
        self.feed(file.read_text(encoding="utf-8"))
        self.close()

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "meta":
            self.meta[a.get("name") or a.get("property") or a.get("http-equiv")] = a.get("content")
        if tag == "link" and a.get("rel") == "canonical":
            self.canonicals.append(a["href"])


class SearchTest(unittest.TestCase):
    def test_korean_homepage(self):
        html = (DOCS / "index.html").read_text(encoding="utf-8")
        meta = Page(DOCS / "index.html").meta
        title = meta["og:title"]
        self.assertTrue(title.startswith("버디스터디"))
        self.assertIn("BuddyStudy", title)
        self.assertIn(f"<title>{title}</title>", html)
        self.assertIn("버디스터디", meta["description"])
        self.assertRegex(html, r"<h1[^>]*>[^<]*버디스터디")
        self.assertEqual(meta["og:url"], SITE)
        graph = json.loads(html.split('type="application/ld+json">', 1)[1].split("</script>", 1)[0])
        self.assertEqual(graph["url"], SITE)
        self.assertEqual(graph["name"], title)
        brand = graph["mainEntity"]
        self.assertEqual((brand["name"], brand["alternateName"]), ("버디스터디", "BuddyStudy"))
        self.assertTrue(brand["sameAs"].endswith("/id6774108938"))

    def test_sitemap_has_only_indexable_canonical_pages(self):
        sitemap = ElementTree.parse(DOCS / "sitemap.xml")
        urls = [e.text for e in sitemap.findall("{*}url/{*}loc")]
        self.assertEqual(len(urls), len(set(urls)))
        for lang in ("", "en/", "ja/"):
            self.assertIn(SITE + lang, urls)
            self.assertIn(SITE + lang + "mcp.html", urls)
            current, = Page(DOCS / lang / "privacy.html").canonicals
            self.assertEqual([url for url in urls if url.startswith(SITE + lang + "privacy-")], [current])
        for url in urls:
            with self.subTest(url=url):
                self.assertTrue(url.startswith(SITE))
                file = DOCS / url.removeprefix(SITE)
                page = Page(file / "index.html" if url.endswith("/") else file)
                self.assertEqual(page.canonicals, [url])
                self.assertNotIn("refresh", page.meta)
                self.assertNotIn("noindex", page.meta.get("robots", "").lower())


if __name__ == "__main__":
    unittest.main()
