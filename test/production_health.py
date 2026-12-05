"""Independent read-only production probe. Never submits bookings or credentials."""
import json
import re
import time
from pathlib import Path
from urllib.request import Request, urlopen

BASE = "https://homehelp-os.vercel.app"
BACKEND = "https://sapwfzxaflwpxliwixxn.supabase.co"
MAX_BYTES = 2_000_000

def fetch(url, headers=None):
    started = time.monotonic()
    with urlopen(Request(url, headers={"User-Agent": "HomeHelp-Production-Health/1.0", **(headers or {})}), timeout=15) as response:
        assert response.status == 200, "Unexpected HTTP response"
        assert response.geturl().startswith(url.split("/")[0] + "//" + url.split("/")[2] + "/"), "Unexpected redirect"
        data = response.read(MAX_BYTES + 1)
        assert len(data) <= MAX_BYTES, "Unexpected response size"
    print(f"OK {url.split('?')[0]} {round((time.monotonic()-started)*1000)} ms")
    return data

def main():
    release = None
    routes = ("/", "/services/", "/cities/", "/book/", "/cart/", "/expenses/", "/account/", "/faq/", "/how-it-works/", "/support/", "/professionals/", "/locality/", "/privacy/", "/terms/", "/cancellation/", "/worker/", "/admin/", "/super-admin/")
    services = tuple("/" + p.parent.as_posix() + "/" for p in sorted(Path("services").glob("*/index.html")))
    assert services, "No service detail routes discovered"
    for route in routes + services:
        html = fetch(BASE + route).decode("utf-8")
        marker = re.search(r'name="homehelp-release" content="([0-9a-f]{24})"', html)
        assert marker, f"Missing release marker: {route}"
        if release is None:
            release = marker.group(1)
        assert marker.group(1) == release, "Different releases across public routes; inspect deployment"
        assert f'/release/{release}/style.css' in html and f'/release/{release}/app.js' in html, "Asset reference mismatch"
    assert b"--homehelp-ui-contract" in fetch(f"{BASE}/release/{release}/style.css")
    assert fetch(f"{BASE}/release/{release}/app.js").strip(), "Empty app script"
    partner = json.loads(fetch(BASE + "/worker/manifest.webmanifest"))
    assert partner.get("id") == "/worker/" and partner.get("start_url") == "/worker/", "Partner manifest mismatch"
    # The same deliberately public key used by the public client, never a service-role key.
    match = re.search(r"const KEY\s*=\s*['\"](sb_publishable_[A-Za-z0-9_-]+)['\"]", Path("src/api.js").read_text())
    assert match, "Missing public API configuration"
    headers = {"apikey": match.group(1), "Accept": "application/json"}
    for query in ("services?select=slug&active=eq.true&limit=1", "zones?select=pincode&enabled=eq.true&limit=1", "service_prices?select=zone_id,service_slug,price_paise&limit=1", "peak_prices?select=zone_id,service_slug&limit=1", "public_testimonials?select=rating,comment&limit=1", "public_service_ratings?select=service_slug&limit=1"):
        rows = json.loads(fetch(f"{BACKEND}/rest/v1/{query}", headers))
        assert isinstance(rows, list), "Unexpected public API response"
    print("Production HTML, release assets and public backend checks passed. No writes performed.")

if __name__ == "__main__":
    main()
