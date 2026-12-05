"""Read-only production browser smoke and lab measurements. No login, orders or writes."""
import json
import os
import statistics
from playwright.sync_api import sync_playwright

BASE = "https://homehelp-os.vercel.app"
BACKEND = "https://sapwfzxaflwpxliwixxn.supabase.co"
REQUIRE_VERSIONED_UI = os.environ.get("HOMEHELP_REQUIRE_VERSIONED_UI") == "true"
routes = ["/", "/services/", "/cities/", "/how-it-works/", "/book/"]
observer = """() => {
  window.qaPerf = {lcp: null, cls: 0};
  try { new PerformanceObserver(list => {
    for (const e of list.getEntries()) window.qaPerf.lcp = e.startTime;
  }).observe({type: 'largest-contentful-paint', buffered: true}); } catch {}
  try { new PerformanceObserver(list => {
    for (const e of list.getEntries()) if (!e.hadRecentInput) window.qaPerf.cls += e.value;
  }).observe({type: 'layout-shift', buffered: true}); } catch {}
}"""
measure = """() => {
 const n = performance.getEntriesByType('navigation')[0];
 const fcp = performance.getEntriesByName('first-contentful-paint')[0];
 return {ttfb_ms: Math.round(n.responseStart), dom_content_loaded_ms: Math.round(n.domContentLoadedEventEnd),
 fcp_ms: fcp ? Math.round(fcp.startTime) : null, lcp_ms: window.qaPerf.lcp === null ? null : Math.round(window.qaPerf.lcp),
 observed_layout_shift_sum: Number(window.qaPerf.cls.toFixed(4)),
 same_origin_transfer_bytes: Math.round(n.transferSize + performance.getEntriesByType('resource').filter(x => x.name.startsWith(location.origin + '/')).reduce((s,x) => s+x.transferSize,0)),
 resources: performance.getEntriesByType('resource').length};
}"""
results = []
with sync_playwright() as pw:
    browser = pw.chromium.launch()
    for width in (390, 1440):
        for route in routes:
            ctx = browser.new_context(viewport={"width": width, "height": 844 if width == 390 else 960}, service_workers="block", reduced_motion="reduce")
            ctx.add_init_script('(' + observer + ')()')
            page = ctx.new_page()
            errors = []
            backend_failures = []
            page.on("pageerror", lambda e: errors.append(str(e)))
            page.on("response", lambda r: backend_failures.append(f"{r.status} {r.url.split('?')[0]}") if r.url.startswith(BACKEND + "/") and r.status >= 400 else None)
            page.on("requestfailed", lambda r: backend_failures.append(f"network failure {r.url.split('?')[0]}") if r.url.startswith(BACKEND + "/") else None)
            response = page.goto(BASE+route, wait_until="domcontentloaded", timeout=30000)
            assert response and response.status == 200, route
            page.locator("main .wrap").wait_for()
            marker = page.locator('meta[name="homehelp-release"]')
            release = marker.get_attribute("content") if marker.count() else None
            if REQUIRE_VERSIONED_UI:
                assert release, "Expected versioned UI release is not live"
            if release:
                assert page.locator("html").evaluate("(el)=>getComputedStyle(el).getPropertyValue('--homehelp-ui-contract').trim()") == "3", (route, "stale CSS")
                assert page.locator('link[rel="stylesheet"]').get_attribute("href") == "/release/"+release+"/style.css"
                assert page.locator('script[type="module"]').get_attribute("src") == "/release/"+release+"/app.js"
            if route == "/":
                page.locator(".hero-img").evaluate("(el)=>el.decode()")
                if release:
                    hero = page.locator(".home-portrait .hero-img")
                    assert hero.evaluate("(el)=>el.currentSrc.endsWith('/assets/professional-1fd821e8.avif')")
                    assert hero.evaluate("(el)=>[el.naturalWidth,el.naturalHeight]") == [640,800]
                    assert hero.bounding_box()["height"] >= 240
                    assert hero.bounding_box()["width"] >= 220
                page.locator(".services-grid .service").first.wait_for()
            elif route == "/book/":
                page.locator("#booking").wait_for()
            elif route == "/cities/":
                page.locator("#areas").get_by_role("heading").first.wait_for()
            page.wait_for_timeout(1500)
            assert not errors, (route, errors)
            assert not backend_failures, (route, backend_failures)
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"), (width,route,"horizontal overflow")
            assert page.locator('footer a[href="/admin/"],footer a[href="/super-admin/"]').count()==0
            stats = page.evaluate(measure)
            results.append({"width":width,"route":route,**stats})
            if release:
                scripts = page.evaluate("performance.getEntriesByType('resource').map(x=>x.name)")
                assert not any(x.endswith(("/enterprise.js","/workspace.js","/customer-panels.js")) for x in scripts), (route,"unused dashboard scripts")
            if route in ("/","/how-it-works/"):
                if release:
                    assert page.locator(".booking-guide").evaluate("(el)=>getComputedStyle(el).display") == "grid"
                    assert page.locator(".guide-step").first.evaluate("(el)=>getComputedStyle(el).display") == "flex"
                    assert page.locator(".guide-phone").evaluate("(el)=>getComputedStyle(el).backgroundColor") == "rgb(255, 255, 255)"
                page.locator('[data-guide="2"]').click()
                assert "Send request" in page.locator("[data-guide-screen]").inner_text()
            ctx.close()
    browser.close()
print(json.dumps({"environment":"GitHub Actions Chromium; cold contexts; service workers blocked; unthrottled network; read-only; not field CWV", "samples":results},indent=2))
for width in (390,1440):
    values=[r["lcp_ms"] for r in results if r["width"]==width and r["lcp_ms"] is not None]
    print(f"{width}px median observed lab LCP: {statistics.median(values) if values else 'unavailable'} ms")
