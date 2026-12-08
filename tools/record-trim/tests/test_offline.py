"""确认双击用的 html 与源码一致，并在本机浏览器里走通生成。"""

from __future__ import annotations

import shutil
import tempfile
import unittest
from pathlib import Path

from build_standalone import LAUNCHER, OUTPUT, build, build_launcher
from record_trim.core import analyze_bytes


class StandaloneHtmlTests(unittest.TestCase):
    def test_committed_file_matches_sources(self) -> None:
        html = build()
        self.assertEqual(OUTPUT.read_text(encoding="utf-8"), html)
        self.assertEqual(LAUNCHER.read_text(encoding="utf-8"), build_launcher(html))
        header = LAUNCHER.read_text(encoding="utf-8").split("###RECORD_TRIM_SCRIPT###", 1)[0]
        header.encode("ascii")

    def test_browser_generates_middle_header(self) -> None:
        if shutil.which("google-chrome") is None and shutil.which("google-chrome-stable") is None:
            self.skipTest("没有 Chrome")
        try:
            from selenium import webdriver
            from selenium.webdriver.chrome.options import Options
            from selenium.webdriver.common.by import By
            from selenium.webdriver.support import expected_conditions as EC
            from selenium.webdriver.support.ui import WebDriverWait
        except ImportError:
            self.skipTest("没有 Selenium")

        with tempfile.TemporaryDirectory() as directory:
            download = Path(directory)
            options = Options()
            options.add_argument("--headless=new")
            options.add_argument("--window-size=1280,900")
            options.add_argument("--no-sandbox")
            options.add_argument("--disable-dev-shm-usage")
            options.add_experimental_option("prefs", {
                "download.default_directory": str(download),
                "download.prompt_for_download": False,
                "download.directory_upgrade": True,
            })
            driver = webdriver.Chrome(options=options)
            try:
                driver.get(OUTPUT.resolve().as_uri())
                wait = WebDriverWait(driver, 15)
                wait.until(EC.presence_of_element_located((By.ID, "sample")))
                self.assertIn("connect-src 'self'", driver.page_source)
                driver.find_element(By.ID, "sample").click()
                wait.until(EC.text_to_be_present_in_element((By.ID, "list"), "批记录页眉"))
                driver.find_element(By.ID, "export").click()
                wait.until(EC.visibility_of_element_located((By.ID, "download")))
                self.assertIn("批记录页眉", driver.find_element(By.ID, "result").text)
                names = driver.execute_script(
                    "return performance.getEntriesByType('resource').map(e => e.name)"
                )
                self.assertFalse(any(str(name).startswith(("http://", "https://")) for name in names))
                driver.find_element(By.ID, "download").click()
                found = None
                for _ in range(40):
                    files = list(download.glob("*.docx"))
                    if files:
                        found = files[0]
                        break
                    driver.implicitly_wait(0.05)
                self.assertIsNotNone(found)
                analysis = analyze_bytes(found.read_bytes())
                self.assertEqual(analysis.sections[0].header_preview, "批记录页眉")
            finally:
                driver.quit()
