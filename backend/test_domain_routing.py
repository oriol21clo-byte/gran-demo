"""Check safe routing insertion against the current Certbot configuration layout."""

from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "deploy" / "connect-domain.py"
CONFIG = """
server {
    server_name gran-agr.ru www.gran-agr.ru;
    root /var/www/gran/releases/3ecbb98206a6;
    location / { try_files $uri $uri/ =404; }
    listen [::]:443 ssl;
    listen 443 ssl;
}
server {
    listen 80;
    server_name gran-agr.ru www.gran-agr.ru;
    return 301 https://$host$request_uri;
}
"""


class DomainRoutingTest(unittest.TestCase):
    def test_only_https_block_is_modified_and_repeat_is_rejected(self):
        with TemporaryDirectory() as directory:
            path = Path(directory) / "nginx"
            path.write_text(CONFIG)
            subprocess.run([sys.executable, SCRIPT, path], check=True, capture_output=True)
            new = path.read_text()
            self.assertEqual(new.count("include /etc/nginx/snippets/gran-public-routes.conf;"), 1)
            self.assertEqual(new.split("server {")[-1], CONFIG.split("server {")[-1])
            repeat = subprocess.run([sys.executable, SCRIPT, path], capture_output=True)
            self.assertNotEqual(repeat.returncode, 0)
            self.assertEqual(path.read_text(), new)

    def test_unexpected_root_is_not_changed(self):
        with TemporaryDirectory() as directory:
            path = Path(directory) / "nginx"
            source = CONFIG.replace("3ecbb98206a6", "another-site")
            path.write_text(source)
            result = subprocess.run([sys.executable, SCRIPT, path], capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(path.read_text(), source)
